import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:barcode/barcode.dart' as bc;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart' as printing;

import '../models/installment.dart';
import '../models/invoice.dart';
import '../models/print_settings_data.dart';
import '../printing/printer_connection.dart';
import '../printing/receipt_builders.dart';
import '../printing/receipt_model.dart';
import '../printing/receipt_people.dart';
import '../printing/receipt_printer.dart';
import '../screens/debts/customer_debt_payment_receipt_screen.dart';
import '../services/database_helper.dart';
import '../services/effective_store_branding.dart';
import '../services/print_settings_repository.dart';
import '../services/thermal_esc_pos_service.dart';
import '../services/thermal_network_printer_service.dart';
import 'app_logger.dart';
import 'theme.dart';
import 'customer_debt_deep_link.dart';
import 'invoice_deep_link.dart';

final NumberFormat _iqdFmt = NumberFormat('#,##0', 'en');

/// مبلغ بالدينار بفواصل الآلاف (25,000 لا 25000) لكل الإيصالات هنا.
String _iqd(num v) => _iqdFmt.format(v.round());

/// Tajawal: عربي + لاتيني (أسماء منتجات، بريد، أرقام) — يقلّل مربعات الاستبدال.
const _kTajawalRegular = 'assets/fonts/Tajawal-Regular.ttf';
const _kTajawalBold = 'assets/fonts/Tajawal-Bold.ttf';
const _kNotoNaskhRegular = 'assets/fonts/NotoNaskhArabic-Regular.ttf';
const _kNotoNaskhBold = 'assets/fonts/NotoNaskhArabic-Bold.ttf';

/// إعدادات الطباعة مع هوية فرع المستخدم الحالي إن وُجدت.
Future<PrintSettingsData> _effectivePrintSettings(
  BuildContext? context,
  PrintSettingsData? printSettings,
) async {
  if (printSettings != null) return printSettings;
  if (context != null && context.mounted) {
    try {
      return await EffectiveStoreBranding.resolveFromContext(context);
    } catch (e) {
      AppLogger.warn('SaleReceiptPdf', 'effective branding fallback: $e');
    }
  }
  return PrintSettingsRepository.instance.load();
}

Future<ReceiptDocument> _receiptDocFor(Invoice invoice) async {
  final id = invoice.id;
  if (id != null) {
    final doc = await ReceiptBuilders.forInvoiceId(id);
    if (doc != null) return doc;
  }
  return ReceiptBuilders.fromInvoice(invoice);
}

/// طابعة حرارية مربوطة بهذا الجهاز (بلوتوث أو شبكة)، أو `null`.
Future<PrinterConnection?> _deviceThermalPrinter(PrintSettingsData s) async {
  final c = await PrinterConnection.load(legacy: s);
  final thermal = c.type == PrinterType.bluetooth || c.type == PrinterType.lan;
  return thermal && c.isConfigured ? c : null;
}

/// يطبع الفاتورة صورةً نقطية (العربي والشعار سليمان) على طابعة الجهاز.
Future<PrintResult> _rasterPrint(
  Invoice invoice,
  PrintSettingsData settings,
  PrinterConnection conn,
) async => ReceiptPrinter.printDocument(
  await _receiptDocFor(invoice),
  settings: settings,
  connection: conn,
);

String _receiptSafe(String? raw) {
  if (raw == null) return '';
  var s = raw.replaceAll('\uFFFD', '').trim();
  s = s.replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '');
  return s;
}

List<pw.Widget> _receiptStoreHeaderBlock(
  PrintSettingsData s, {
  required pw.Font font,
  required pw.Font fontBold,
}) {
  final out = <pw.Widget>[];
  final logo = s.storeLogoBytes;
  if (logo != null) {
    try {
      out.add(pw.Center(child: pw.Image(pw.MemoryImage(logo), height: 56)));
      out.add(pw.SizedBox(height: 6));
    } catch (e) {
      // شعار تالف لا يجوز أن يمنع طباعة الإيصال.
      AppLogger.warn('SaleReceiptPdf', 'store logo skipped: $e');
    }
  }
  final title = _receiptSafe(s.storeTitleLine);
  if (title.isNotEmpty) {
    out.add(
      pw.Center(
        child: pw.Text(
          title,
          style: pw.TextStyle(font: fontBold, fontSize: 14),
          textDirection: pw.TextDirection.rtl,
        ),
      ),
    );
    out.add(pw.SizedBox(height: 4));
  }
  for (final line in s.receiptStoreContactLines) {
    out.add(
      pw.Center(
        child: pw.Text(
          line,
          style: pw.TextStyle(font: font, fontSize: 10),
          textDirection: pw.TextDirection.rtl,
        ),
      ),
    );
    out.add(pw.SizedBox(height: 2));
  }
  if (out.isNotEmpty) {
    out.add(pw.SizedBox(height: 4));
  }
  return out;
}

String _itemNameForReceipt(InvoiceItem e) {
  final base = _receiptSafe(e.productName);
  final color = _receiptSafe(e.variantColorNameSnapshot);
  final size = _receiptSafe(e.variantSizeSnapshot);
  final isClothing = e.productVariantId != null;
  if (!isClothing) return base;

  final parts = <String>[
    if (color.isNotEmpty) color,
    if (size.isNotEmpty) size,
  ];
  if (parts.isEmpty) return base;
  if (base.isEmpty) return parts.join(' - ');
  return '$base (${parts.join(' - ')})';
}

String _opIdText(Invoice invoice) {
  final id = invoice.id;
  if (id == null) return '-';
  return id.toString();
}

String _customerLineValue(Invoice invoice) {
  final v = _receiptSafe(invoice.customerName);
  return v;
}

bool _omitReceiptPaymentLine(Invoice invoice, PrintSettingsData s) {
  return invoice.type == InvoiceType.delivery && s.receiptShowBuyerAddressQr;
}

/// نص عربي مرتب يُمسَح من QR (وليس JSON) ليكون مفهوماً في أي قارئ.
String buildReceiptQrPlainText({
  required Invoice invoice,
  required double subtotalBeforeDiscount,
  int maxUtf8Bytes = 950,
  PrintSettingsData? printSettings,
}) {
  final df = DateFormat('yyyy/MM/dd HH:mm');
  final ps = printSettings;
  final omitPay = ps != null && _omitReceiptPaymentLine(invoice, ps);
  String compose(List<String> itemLines) {
    final customerVal = _customerLineValue(invoice);
    // بريد الدخول لا يُكتب في QR الزبون؛ الاسم الحقيقي يُطبع على الورقة.
    final staffRaw = _receiptSafe(invoice.createdByUserName);
    final staff = ReceiptPeople.looksLikeEmail(staffRaw) ? '' : staffRaw;
    final buf = StringBuffer()
      ..writeln('إيصال بيع')
      ..writeln('----------------')
      ..writeln('رقم العملية: ${_opIdText(invoice)}')
      ..writeln('التاريخ: ${df.format(invoice.date)}');
    if (customerVal.isEmpty) {
      buf.writeln('العميل:');
    } else {
      buf.writeln('العميل: $customerVal');
    }
    if (omitPay) {
      buf.writeln('إيصال توصيل — تفاصيل الموقع عبر الرمز أسفل الإيصال');
    } else {
      buf.writeln('طريقة الدفع: ${salePaymentLabel(invoice.type)}');
    }
    if (staff.isNotEmpty) {
      buf.writeln('الموظف: $staff');
    }
    buf
      ..writeln('----------------')
      ..writeln('الأصناف:');
    for (final line in itemLines) {
      buf.writeln(line);
    }
    buf
      ..writeln('----------------')
      ..writeln(
        'قبل الخصم: ${_iqd(subtotalBeforeDiscount)} دينار عراقي',
      )
      ..writeln('الخصم: ${_iqd(invoice.discount)} د.ع')
      ..writeln('الضريبة: ${_iqd(invoice.tax)} د.ع');
    if (invoice.loyaltyDiscount > 0) {
      buf.writeln(
        'خصم ولاء: ${_iqd(invoice.loyaltyDiscount)} د.ع',
      );
    }
    buf
      ..writeln('الإجمالي: ${_iqd(invoice.total)} د.ع')
      ..writeln('رمز الشريط: INV-${invoice.id ?? 0}');
    return buf.toString().trimRight();
  }

  final fullItemLines = invoice.items
      .map(
        (e) =>
            '• ${_itemNameForReceipt(e)}  |  العدد: ${e.quantity}  |  ${_iqd(e.total)} د.ع',
      )
      .toList();

  var text = compose(fullItemLines);
  if (utf8.encode(text).length <= maxUtf8Bytes) return text;

  for (var keep = fullItemLines.length - 1; keep >= 0; keep--) {
    final shortened = <String>[
      ...fullItemLines.take(keep),
      if (keep < fullItemLines.length)
        '… و${fullItemLines.length - keep} صنفاً آخر (التفاصيل في النظام)',
    ];
    text = compose(shortened);
    if (utf8.encode(text).length <= maxUtf8Bytes) return text;
  }

  final cv = _customerLineValue(invoice);
  final custQr = cv.isEmpty ? 'العميل:' : 'العميل: $cv';
  final payLine = omitPay
      ? 'إيصال توصيل — رمز الموقع أسفل الإيصال'
      : 'الدفع: ${salePaymentLabel(invoice.type)}';
  return '''
إيصال بيع
رقم العملية: ${_opIdText(invoice)}
التاريخ: ${df.format(invoice.date)}
$custQr
الإجمالي: ${_iqd(invoice.total)} د.ع
$payLine
رمز الشريط: INV-${invoice.id ?? 0}'''
      .trim();
}

/// رابط Google Maps من عنوان أو وصف نصي (حمولة QR للهاتف).
String googleMapsSearchUrlFromAddress(String? rawAddress) {
  final t = _receiptSafe(rawAddress);
  if (t.isEmpty) return '';
  return 'https://www.google.com/maps/search/?api=1&query=${Uri.encodeQueryComponent(t)}';
}

String salePaymentLabel(InvoiceType t) {
  switch (t) {
    case InvoiceType.cash:
      return 'نقدي';
    case InvoiceType.credit:
      return 'دين';
    case InvoiceType.installment:
      return 'تقسيط';
    case InvoiceType.delivery:
      return 'توصيل';
    case InvoiceType.debtCollection:
      return 'تحصيل دين';
    case InvoiceType.installmentCollection:
      return 'تسديد قسط';
    case InvoiceType.supplierPayment:
      return 'دفع مورد';
    case InvoiceType.openingDebt:
      return 'رصيد افتتاحي';
  }
}

List<pw.Widget> _receiptCreditSummaryWidgets(
  Invoice inv,
  pw.Font font,
  pw.Font fontBold,
) {
  if (inv.type != InvoiceType.credit) return [];
  final paid = inv.advancePayment;
  final rem = (inv.total - inv.advancePayment).clamp(0.0, 1e18);
  return [
    pw.SizedBox(height: 10),
    pw.Divider(thickness: 0.7, color: PdfColors.grey600),
    pw.SizedBox(height: 6),
    pw.Text(
      'ملخص البيع بالدين',
      style: pw.TextStyle(font: fontBold, fontSize: 12),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.SizedBox(height: 4),
    pw.Text(
      'الإجمالي على الفاتورة: ${_iqd(inv.total)} د.ع',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'الواصل (المدفوع الآن): ${_iqd(paid)} د.ع',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'المتبقي على الحساب: ${_iqd(rem)} د.ع',
      style: pw.TextStyle(font: fontBold, fontSize: 12),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
  ];
}

List<pw.Widget> _receiptInstallmentFinanceWidgets(
  Invoice inv,
  pw.Font font,
  pw.Font fontBold,
) {
  if (inv.type != InvoiceType.installment) return [];
  final rawFinanced = inv.total - inv.advancePayment;
  final financed = inv.installmentFinancedAmount > 1e-6
      ? inv.installmentFinancedAmount
      : (rawFinanced < 0 ? 0.0 : rawFinanced);
  final pct = inv.installmentInterestPct;
  final months = inv.installmentPlannedMonths;
  final interestAmt = inv.installmentInterestAmount;
  final totalWith = inv.installmentTotalWithInterest;
  final monthly = inv.installmentSuggestedMonthly;
  return [
    pw.SizedBox(height: 10),
    pw.Divider(thickness: 0.7, color: PdfColors.grey600),
    pw.SizedBox(height: 6),
    pw.Text(
      'ملخص التقسيط (سعر البيع والفائدة)',
      style: pw.TextStyle(font: fontBold, fontSize: 12),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.SizedBox(height: 4),
    pw.Text(
      'إجمالي الفاتورة (سعر البيع): ${_iqd(inv.total)} د.ع',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'المقدّم / الدفعة الأولى: ${_iqd(inv.advancePayment)} د.ع',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'المبلغ بعد المقدّم (متبقٍ للتقسيط): ${_iqd(financed)} د.ع',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'نسبة الفائدة: ${pct % 1 == 0 ? pct.toInt().toString() : pct.toStringAsFixed(2)}٪',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'قيمة الفائدة: ${_iqd(interestAmt)} د.ع',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'الإجمالي مع الفائدة: ${_iqd(totalWith > 1e-6 ? totalWith : financed + interestAmt)} د.ع',
      style: pw.TextStyle(font: fontBold, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'عدد الأشهر المخططة: ${months > 0 ? months.toString() : '—'}',
      style: pw.TextStyle(font: font, fontSize: 11),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
    pw.Text(
      'القسط الشهري المقترح: ${monthly > 1e-6 ? '${_iqd(monthly)} د.ع' : '—'}',
      style: pw.TextStyle(font: fontBold, fontSize: 12),
      textAlign: pw.TextAlign.right,
      textDirection: pw.TextDirection.rtl,
    ),
  ];
}

Future<({pw.Font regular, pw.Font bold})> _loadReceiptFonts() async {
  Future<({pw.Font regular, pw.Font bold})?> tryPair(
    String reg,
    String bld,
  ) async {
    try {
      final r = await rootBundle.load(reg);
      final b = await rootBundle.load(bld);
      return (regular: pw.Font.ttf(r), bold: pw.Font.ttf(b));
    } catch (_) {
      return null;
    }
  }

  final t = await tryPair(_kTajawalRegular, _kTajawalBold);
  if (t != null) return t;

  final n = await tryPair(_kNotoNaskhRegular, _kNotoNaskhBold);
  if (n != null) return n;

  try {
    final pair =
        await Future.wait([
          printing.PdfGoogleFonts.notoNaskhArabicRegular(),
          printing.PdfGoogleFonts.notoNaskhArabicBold(),
        ]).timeout(
          const Duration(seconds: 8),
          onTimeout: () => throw TimeoutException('pdf fonts'),
        );
    return (regular: pair[0], bold: pair[1]);
  } catch (_) {
    return (regular: pw.Font.helvetica(), bold: pw.Font.helveticaBold());
  }
}

/// حمولة QR الثانوي على إيصال البيع: يفتح التطبيق (فاتورة / ديون عميل / خرائط) حسب نوع البيع.
({String payload, String title, String subtitle})
saleReceiptSecondaryQrForInvoice({
  required Invoice invoice,
  required double subtotalBeforeDiscount,
  required PrintSettingsData printSettings,
}) {
  final id = invoice.id;
  final plain = buildReceiptQrPlainText(
    invoice: invoice,
    subtotalBeforeDiscount: subtotalBeforeDiscount,
    printSettings: printSettings,
  );

  switch (invoice.type) {
    case InvoiceType.cash:
      if (id != null && id > 0) {
        return (
          payload: InvoiceDeepLink.uriForInvoiceId(
            id,
            globalId: invoice.globalId,
          ),
          title: 'تفاصيل الفاتورة',
          subtitle: 'امسح لفتح التفاصيل في التطبيق',
        );
      }
      return (
        payload: plain,
        title: 'تفاصيل الفاتورة',
        subtitle: 'ملخص الإيصال كنص',
      );
    case InvoiceType.credit:
    case InvoiceType.openingDebt:
      final cid = invoice.customerId;
      if (cid != null && cid > 0) {
        return (
          payload: CustomerDebtDeepLink.uriForCustomerId(cid),
          title: 'ملف العميل المدين',
          subtitle: 'تفاصيل الدين',
        );
      }
      if (id != null && id > 0) {
        return (
          payload: InvoiceDeepLink.uriForInvoiceId(
            id,
            globalId: invoice.globalId,
          ),
          title: 'تفاصيل الفاتورة',
          subtitle: 'امسح لفتح التفاصيل في التطبيق',
        );
      }
      return (
        payload: plain,
        title: 'تفاصيل الفاتورة',
        subtitle: 'ملخص الإيصال',
      );
    case InvoiceType.installment:
      if (id != null && id > 0) {
        return (
          payload: InvoiceDeepLink.uriForInvoiceId(
            id,
            globalId: invoice.globalId,
          ),
          title: 'خطة التقسيط',
          subtitle: 'جدول الأقساط ومواعيد الاستحقاق',
        );
      }
      return (payload: plain, title: 'خطة التقسيط', subtitle: 'ملخص الإيصال');
    case InvoiceType.delivery:
      final maps = googleMapsSearchUrlFromAddress(invoice.deliveryAddress);
      if (maps.isNotEmpty) {
        return (
          payload: maps,
          title: 'خريطة التوصيل',
          subtitle: 'فتح في خرائط Google',
        );
      }
      if (id != null && id > 0) {
        return (
          payload: InvoiceDeepLink.uriForInvoiceId(
            id,
            globalId: invoice.globalId,
          ),
          title: 'تفاصيل الفاتورة',
          subtitle: 'امسح لفتح التفاصيل في التطبيق',
        );
      }
      return (payload: plain, title: 'تفاصيل', subtitle: 'ملخص الإيصال');
    case InvoiceType.debtCollection:
    case InvoiceType.installmentCollection:
    case InvoiceType.supplierPayment:
      if (id != null && id > 0) {
        return (
          payload: InvoiceDeepLink.uriForInvoiceId(
            id,
            globalId: invoice.globalId,
          ),
          title: 'تفاصيل السند',
          subtitle: 'امسح لفتح تفاصيل السند في التطبيق',
        );
      }
      return (payload: plain, title: 'تفاصيل السند', subtitle: 'ملخص الإيصال');
  }
}

/// طباعة إيصال بيع: باركود رقمي + QR يحمل نصاً عربياً مرتباً.
class SaleReceiptPdf {
  /// صفّ استرجاع (Code128 على `INV-{id}`) + QR — يسار QR، يمين الباركود.
  /// [barcodeInvoiceId] ≤ 0 يخفي عمود الباركود حتى لو [showBarcode] = true.
  static List<pw.Widget> _receiptCodesFooterRow({
    required pw.Font font,
    required pw.Font fontBold,
    required String secondaryPayload,
    required String secondaryTitle,
    required String secondarySubtitle,
    required bool showBarcode,
    required bool showSecondaryQr,
    required int barcodeInvoiceId,
  }) {
    final barcodeOk = showBarcode && barcodeInvoiceId > 0;
    if (!barcodeOk && !showSecondaryQr) return [];

    pw.Widget barcodeColumn() => pw.Column(
      children: [
        pw.Text(
          'استرجاع المواد',
          style: pw.TextStyle(font: fontBold, fontSize: 9),
          textAlign: pw.TextAlign.center,
          textDirection: pw.TextDirection.rtl,
        ),
        pw.SizedBox(height: 4),
        pw.Center(
          child: pw.BarcodeWidget(
            barcode: bc.Barcode.code128(),
            data: 'INV-$barcodeInvoiceId',
            width: 168,
            height: 42,
            drawText: false,
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Center(
          child: pw.Text(
            'INV-$barcodeInvoiceId',
            style: pw.TextStyle(font: font, fontSize: 10),
            textDirection: pw.TextDirection.ltr,
          ),
        ),
      ],
    );

    pw.Widget qrColumn() => pw.Column(
      children: [
        pw.Text(
          secondaryTitle,
          style: pw.TextStyle(font: fontBold, fontSize: 9),
          textAlign: pw.TextAlign.center,
          textDirection: pw.TextDirection.rtl,
        ),
        pw.SizedBox(height: 4),
        pw.Center(
          child: pw.BarcodeWidget(
            barcode: bc.Barcode.qrCode(),
            data: secondaryPayload,
            width: 110,
            height: 110,
            drawText: false,
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          secondarySubtitle,
          style: pw.TextStyle(font: font, fontSize: 8),
          textAlign: pw.TextAlign.center,
          textDirection: pw.TextDirection.rtl,
        ),
      ],
    );

    if (barcodeOk && showSecondaryQr) {
      return [
        pw.SizedBox(height: 16),
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Expanded(child: qrColumn()),
            pw.SizedBox(width: 12),
            pw.Expanded(child: barcodeColumn()),
          ],
        ),
      ];
    }
    if (barcodeOk) {
      return [pw.SizedBox(height: 16), pw.Center(child: barcodeColumn())];
    }
    return [pw.SizedBox(height: 16), pw.Center(child: qrColumn())];
  }

  static List<pw.Widget> _receiptSaleCodesFooter({
    required Invoice invoice,
    required pw.Font font,
    required pw.Font fontBold,
    required String secondaryPayload,
    required String secondaryTitle,
    required String secondarySubtitle,
    required bool showBarcode,
    required bool showSecondaryQr,
  }) {
    return _receiptCodesFooterRow(
      font: font,
      fontBold: fontBold,
      secondaryPayload: secondaryPayload,
      secondaryTitle: secondaryTitle,
      secondarySubtitle: secondarySubtitle,
      showBarcode: showBarcode,
      showSecondaryQr: showSecondaryQr,
      barcodeInvoiceId: invoice.id ?? 0,
    );
  }

  /// يبني ملف PDF كبايتات (للمعاينة داخل التطبيق أو المشاركة).
  static Future<Uint8List> buildPdfBytes({
    required Invoice invoice,
    required double subtotalBeforeDiscount,
    PdfPageFormat pageFormat = PdfPageFormat.a4,
    PrintSettingsData? settings,
  }) async {
    final s = settings ?? PrintSettingsData.defaults();
    final fonts = await _loadReceiptFonts();
    final font = fonts.regular;
    final fontBold = fonts.bold;

    final omitPayPdf = _omitReceiptPaymentLine(invoice, s);
    final secondaryQr = saleReceiptSecondaryQrForInvoice(
      invoice: invoice,
      subtotalBeforeDiscount: subtotalBeforeDiscount,
      printSettings: s,
    );
    final mapsForDelivery = googleMapsSearchUrlFromAddress(
      invoice.deliveryAddress,
    );
    final isDeliveryMapsQr =
        invoice.type == InvoiceType.delivery && mapsForDelivery.isNotEmpty;
    final showSecondaryQr =
        secondaryQr.payload.isNotEmpty &&
        (s.receiptShowQr || (isDeliveryMapsQr && s.receiptShowBuyerAddressQr));

    InstallmentPlan? saleInstallmentPlan;
    if (invoice.type == InvoiceType.installment && invoice.id != null) {
      try {
        saleInstallmentPlan = await DatabaseHelper()
            .getInstallmentPlanByInvoiceId(invoice.id!);
      } catch (_) {}
    }

    final pdf = pw.Document();
    final df = DateFormat('dd/MM/yyyy HH:mm', 'en_US');

    final customerVal = _customerLineValue(invoice);
    final opId = _opIdText(invoice);
    final staffName = await ReceiptPeople.nameFor(
      _receiptSafe(invoice.createdByUserName),
      ownerName: s.storeOwnerName,
    );

    pdf.addPage(
      pw.Page(
        pageFormat: pageFormat,
        theme: pw.ThemeData.withFont(base: font, bold: fontBold),
        build: (context) {
          final buyerAddressQrWidgets = <pw.Widget>[];
          if (s.receiptShowBuyerAddressQr &&
              invoice.type != InvoiceType.delivery) {
            final locUrl = googleMapsSearchUrlFromAddress(
              invoice.deliveryAddress,
            );
            if (locUrl.isNotEmpty) {
              final addrLine = _receiptSafe(invoice.deliveryAddress);
              buyerAddressQrWidgets.addAll([
                pw.SizedBox(height: 14),
                pw.Center(
                  child: pw.Text(
                    'QR عنوان المشتري',
                    style: pw.TextStyle(font: fontBold, fontSize: 10),
                    textAlign: pw.TextAlign.center,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
                pw.SizedBox(height: 6),
                pw.Center(
                  child: pw.BarcodeWidget(
                    barcode: bc.Barcode.qrCode(),
                    data: locUrl,
                    width: 108,
                    height: 108,
                    drawText: false,
                  ),
                ),
                pw.SizedBox(height: 4),
                pw.Center(
                  child: pw.Text(
                    'امسح لفتح الموقع على الخرائط',
                    style: pw.TextStyle(font: font, fontSize: 9),
                    textAlign: pw.TextAlign.center,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
                if (addrLine.isNotEmpty) ...[
                  pw.SizedBox(height: 4),
                  pw.Text(
                    addrLine.length > 200
                        ? '${addrLine.substring(0, 200)}…'
                        : addrLine,
                    style: pw.TextStyle(font: font, fontSize: 8),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                    maxLines: 5,
                    overflow: pw.TextOverflow.clip,
                  ),
                ],
              ]);
            }
          }

          return pw.Padding(
            padding: const pw.EdgeInsets.all(28),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                ..._receiptStoreHeaderBlock(s, font: font, fontBold: fontBold),
                pw.Center(
                  child: pw.Text(
                    'إيصال بيع',
                    style: pw.TextStyle(font: fontBold, fontSize: 18),
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
                pw.SizedBox(height: 10),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: pw.BoxDecoration(
                    border: pw.Border.all(color: PdfColors.grey700, width: 1),
                    borderRadius: const pw.BorderRadius.all(
                      pw.Radius.circular(4),
                    ),
                  ),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      pw.Text(
                        'رقم العملية',
                        style: pw.TextStyle(font: font, fontSize: 11),
                        textAlign: pw.TextAlign.right,
                        textDirection: pw.TextDirection.rtl,
                      ),
                      pw.SizedBox(height: 4),
                      pw.Center(
                        child: pw.Text(
                          opId,
                          style: pw.TextStyle(font: fontBold, fontSize: 22),
                          textDirection: pw.TextDirection.ltr,
                        ),
                      ),
                    ],
                  ),
                ),
                pw.SizedBox(height: 10),
                pw.Text(
                  'التاريخ والوقت: ${df.format(invoice.date)}',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (customerVal.isEmpty)
                  pw.Text(
                    'العميل:',
                    style: pw.TextStyle(font: font, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  )
                else
                  pw.Text(
                    'العميل: $customerVal',
                    style: pw.TextStyle(font: font, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                if (!omitPayPdf)
                  pw.Text(
                    'طريقة الدفع: ${salePaymentLabel(invoice.type)}',
                    style: pw.TextStyle(font: font, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  )
                else
                  pw.Text(
                    'إيصال توصيل — تفاصيل الموقع عبر الرمز في أسفل الصفحة.',
                    style: pw.TextStyle(font: font, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                if (_receiptSafe(invoice.deliveryAddress).isNotEmpty) ...[
                  pw.SizedBox(height: 4),
                  pw.Text(
                    'العنوان: ${_receiptSafe(invoice.deliveryAddress)}',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                    maxLines: 6,
                    overflow: pw.TextOverflow.clip,
                  ),
                ],
                if (staffName.isNotEmpty)
                  pw.Text(
                    'الموظف: $staffName',
                    style: pw.TextStyle(font: font, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                pw.SizedBox(height: 10),
                pw.Divider(thickness: 0.7, color: PdfColors.grey600),
                pw.SizedBox(height: 6),
                pw.Table(
                  border: pw.TableBorder.all(
                    color: PdfColors.grey400,
                    width: 0.6,
                  ),
                  columnWidths: {
                    0: const pw.FlexColumnWidth(3.2),
                    1: const pw.FlexColumnWidth(1),
                    2: const pw.FlexColumnWidth(1.1),
                    3: const pw.FlexColumnWidth(1.2),
                  },
                  children: [
                    pw.TableRow(
                      decoration: const pw.BoxDecoration(
                        color: PdfColors.grey300,
                      ),
                      children: [
                        _cell('الصنف', fontBold, 10, true),
                        _cell('الكمية', fontBold, 10, true),
                        _cell('السعر', fontBold, 10, true),
                        _cell('المجموع', fontBold, 10, true),
                      ],
                    ),
                    ...invoice.items.map(
                      (e) => pw.TableRow(
                        children: [
                          _cell(
                            _itemNameForReceipt(e).isEmpty
                                ? '-'
                                : _itemNameForReceipt(e),
                            font,
                            9.5,
                            true,
                          ),
                          _cell('${e.quantity}', font, 9.5, false),
                          _cell(_iqd(e.price), font, 9.5, false),
                          _cell(
                            '${_iqd(e.total)} د.ع',
                            font,
                            9.5,
                            false,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                pw.SizedBox(height: 10),
                pw.Divider(thickness: 0.7, color: PdfColors.grey600),
                pw.SizedBox(height: 6),
                pw.Text(
                  'المجموع قبل الخصم: ${_iqd(subtotalBeforeDiscount)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  invoice.discountPercent > 0
                      ? 'خصم ${invoice.discountPercent.toStringAsFixed(2)}٪: ${_iqd(invoice.discount)} د.ع'
                      : 'خصم: ${_iqd(invoice.discount)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'الضريبة: ${_iqd(invoice.tax)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (invoice.loyaltyDiscount > 0) ...[
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'خصم ولاء: ${_iqd(invoice.loyaltyDiscount)} د.ع',
                    style: pw.TextStyle(font: font, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ],
                pw.SizedBox(height: 4),
                pw.Text(
                  'الإجمالي النهائي: ${_iqd(invoice.total)} د.ع',
                  style: pw.TextStyle(font: fontBold, fontSize: 13),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                ..._receiptInstallmentFinanceWidgets(invoice, font, fontBold),
                ...SaleReceiptPdf._receiptInstallmentScheduleTableWidgets(
                  invoice,
                  saleInstallmentPlan,
                  font,
                  fontBold,
                ),
                ..._receiptCreditSummaryWidgets(invoice, font, fontBold),
                if (_receiptSafe(s.footerExtra).isNotEmpty) ...[
                  pw.SizedBox(height: 10),
                  pw.Divider(thickness: 0.5, color: PdfColors.grey500),
                  pw.SizedBox(height: 6),
                  pw.Text(
                    _receiptSafe(s.footerExtra),
                    style: pw.TextStyle(font: font, fontSize: 9),
                    textAlign: pw.TextAlign.center,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ],
                ...SaleReceiptPdf._receiptSaleCodesFooter(
                  invoice: invoice,
                  font: font,
                  fontBold: fontBold,
                  secondaryPayload: secondaryQr.payload,
                  secondaryTitle: secondaryQr.title,
                  secondarySubtitle: secondaryQr.subtitle,
                  showBarcode: s.receiptShowBarcode,
                  showSecondaryQr: showSecondaryQr,
                ),
                ...buyerAddressQrWidgets,
              ],
            ),
          );
        },
      ),
    );

    return pdf.save();
  }

  static pw.Widget _cell(String text, pw.Font font, double size, bool rtl) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
      child: pw.Text(
        text,
        style: pw.TextStyle(font: font, fontSize: size),
        textAlign: rtl ? pw.TextAlign.right : pw.TextAlign.center,
        textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        maxLines: 4,
        overflow: pw.TextOverflow.clip,
      ),
    );
  }

  static List<Installment> _orderedInstallmentsForPlan(InstallmentPlan plan) {
    final list = List<Installment>.from(plan.installments);
    list.sort((a, b) => a.dueDate.compareTo(b.dueDate));
    return list;
  }

  static String _installmentDayFmt(DateTime d) =>
      DateFormat('dd/MM/yyyy', 'en').format(d);

  static List<pw.Widget> _receiptInstallmentScheduleTableWidgets(
    Invoice inv,
    InstallmentPlan? plan,
    pw.Font font,
    pw.Font fontBold,
  ) {
    if (inv.type != InvoiceType.installment ||
        plan == null ||
        plan.installments.isEmpty) {
      return [];
    }
    final ord = _orderedInstallmentsForPlan(plan);
    final rows = <pw.Widget>[
      pw.SizedBox(height: 10),
      pw.Divider(thickness: 0.5, color: PdfColors.grey500),
      pw.SizedBox(height: 6),
      pw.Text(
        'جدول الأقساط (حسب تاريخ الاستحقاق)',
        style: pw.TextStyle(font: fontBold, fontSize: 12),
        textAlign: pw.TextAlign.right,
        textDirection: pw.TextDirection.rtl,
      ),
      pw.SizedBox(height: 6),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
        columnWidths: {
          0: const pw.FlexColumnWidth(0.55),
          1: const pw.FlexColumnWidth(1.15),
          2: const pw.FlexColumnWidth(0.95),
          3: const pw.FlexColumnWidth(0.75),
          4: const pw.FlexColumnWidth(1.1),
        },
        children: [
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: PdfColors.grey300),
            children: [
              _cell('#', fontBold, 9, true),
              _cell('الاستحقاق', fontBold, 9, true),
              _cell('المبلغ', fontBold, 9, true),
              _cell('الحالة', fontBold, 9, true),
              _cell('تاريخ التسديد', fontBold, 9, true),
            ],
          ),
          ...ord.asMap().entries.map((e) {
            final n = e.key + 1;
            final i = e.value;
            final st = i.paid ? 'مسدد' : 'مستحق';
            final pd = i.paid && i.paidDate != null
                ? _installmentDayFmt(i.paidDate!)
                : '—';
            return pw.TableRow(
              children: [
                _cell('$n', font, 9, false),
                _cell(_installmentDayFmt(i.dueDate), font, 9, false),
                _cell('${_iqd(i.amount)} د.ع', font, 9, false),
                _cell(st, font, 9, true),
                _cell(pd, font, 9, false),
              ],
            );
          }),
        ],
      ),
    ];
    final unpaidHints = <pw.Widget>[];
    for (var k = 0; k < ord.length; k++) {
      final i = ord[k];
      if (!i.paid) {
        unpaidHints.add(
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 3),
            child: pw.Text(
              'القسط رقم ${k + 1} (${_iqd(i.amount)} د.ع) مستحق في ${_installmentDayFmt(i.dueDate)}',
              style: pw.TextStyle(font: font, fontSize: 10),
              textAlign: pw.TextAlign.right,
              textDirection: pw.TextDirection.rtl,
            ),
          ),
        );
      }
    }
    if (unpaidHints.isNotEmpty) {
      rows.addAll([
        pw.SizedBox(height: 8),
        pw.Text(
          'الأقساط المتبقية (تذكير بالمواعيد)',
          style: pw.TextStyle(font: fontBold, fontSize: 11),
          textAlign: pw.TextAlign.right,
          textDirection: pw.TextDirection.rtl,
        ),
        ...unpaidHints,
      ]);
    }
    return rows;
  }

  /// إيصال بعد تسديد قسط: يعرض كل الأقساط المسددة (مع تمييز عملية اليوم) والمتبقية ومواعيدها.
  static Future<Uint8List> buildInstallmentPaymentReceiptBytes({
    required InstallmentPlan plan,
    required int justPaidInstallmentId,
    Invoice? invoice,
    int? receiptInvoiceId,
    PdfPageFormat pageFormat = PdfPageFormat.a4,
    PrintSettingsData? settings,
  }) async {
    final s = settings ?? PrintSettingsData.defaults();
    final fonts = await _loadReceiptFonts();
    final font = fonts.regular;
    final fontBold = fonts.bold;
    final df = DateFormat('dd/MM/yyyy HH:mm', 'en_US');
    final now = DateTime.now();
    final ord = _orderedInstallmentsForPlan(plan);
    final paidChrono = ord.where((i) => i.paid).toList()
      ..sort((a, b) {
        final ad = a.paidDate ?? a.dueDate;
        final bd = b.paidDate ?? b.dueDate;
        return ad.compareTo(bd);
      });

    final invId = invoice?.id ?? plan.invoiceId;
    final qrPayload = invId > 0
        ? InvoiceDeepLink.uriForInvoiceId(invId, globalId: invoice?.globalId)
        : 'خطة تقسيط #${plan.id ?? 0}';

    final pdf = pw.Document();
    pdf.addPage(
      pw.Page(
        pageFormat: pageFormat,
        theme: pw.ThemeData.withFont(base: font, bold: fontBold),
        build: (context) {
          final paidLines = <pw.Widget>[];
          for (final p in paidChrono) {
            final idx = ord.indexOf(p) + 1;
            final isToday = p.id == justPaidInstallmentId;
            final paidWhen = p.paidDate != null
                ? _installmentDayFmt(p.paidDate!)
                : '—';
            paidLines.add(
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 4),
                child: pw.Text(
                  'القسط $idx — ${_iqd(p.amount)} د.ع — استحق ${_installmentDayFmt(p.dueDate)} — سُدد $paidWhen${isToday ? '  (عملية اليوم)' : ''}',
                  style: pw.TextStyle(
                    font: isToday ? fontBold : font,
                    fontSize: isToday ? 10.5 : 10,
                  ),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
              ),
            );
          }

          final unpaidBlock = <pw.Widget>[];
          for (var k = 0; k < ord.length; k++) {
            final ins = ord[k];
            if (!ins.paid) {
              unpaidBlock.add(
                pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 3),
                  child: pw.Text(
                    'القسط رقم ${k + 1} (${_iqd(ins.amount)} د.ع) مستحق في ${_installmentDayFmt(ins.dueDate)}',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
              );
            }
          }

          return pw.Padding(
            padding: const pw.EdgeInsets.all(28),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                ..._receiptStoreHeaderBlock(s, font: font, fontBold: fontBold),
                pw.Center(
                  child: pw.Text(
                    'إيصال تسديد قسط',
                    style: pw.TextStyle(font: fontBold, fontSize: 18),
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
                pw.SizedBox(height: 10),
                pw.Text(
                  'التاريخ والوقت: ${df.format(now)}',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'خطة التقسيط: #${plan.id ?? '—'}',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (invId > 0)
                  pw.Text(
                    'الفاتورة الأصلية: #$invId',
                    style: pw.TextStyle(font: fontBold, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                if (receiptInvoiceId != null && receiptInvoiceId > 0)
                  pw.Text(
                    'سند القبض (قائمة الفواتير): #$receiptInvoiceId',
                    style: pw.TextStyle(font: fontBold, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                pw.Text(
                  'العميل: ${_receiptSafe(plan.customerName.isEmpty ? 'عميل' : plan.customerName)}',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 8),
                pw.Divider(color: PdfColors.grey600),
                pw.SizedBox(height: 6),
                pw.Text(
                  'الأقساط المسددة (بالترتيب الزمني للتسديد)',
                  style: pw.TextStyle(font: fontBold, fontSize: 12),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (paidLines.isEmpty)
                  pw.Text(
                    '— لا توجد أقساط مسددة بعد —',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  )
                else
                  ...paidLines,
                if (unpaidBlock.isNotEmpty) ...[
                  pw.SizedBox(height: 12),
                  pw.Divider(color: PdfColors.grey500),
                  pw.SizedBox(height: 6),
                  pw.Text(
                    'الأقساط المتبقية ومواعيد الاستحقاق',
                    style: pw.TextStyle(font: fontBold, fontSize: 12),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                  ...unpaidBlock,
                ] else ...[
                  pw.SizedBox(height: 10),
                  pw.Text(
                    'اكتمل سداد جميع الأقساط لهذه الخطة.',
                    style: pw.TextStyle(
                      font: fontBold,
                      fontSize: 11,
                      color: PdfColors.green800,
                    ),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ],
                pw.SizedBox(height: 16),
                if (s.receiptShowQr) ...[
                  pw.Center(
                    child: pw.BarcodeWidget(
                      barcode: bc.Barcode.qrCode(),
                      data: qrPayload,
                      width: 110,
                      height: 110,
                      drawText: false,
                    ),
                  ),
                  pw.SizedBox(height: 6),
                  pw.Center(
                    child: pw.Text(
                      invId > 0
                          ? 'امسح لفتح تفاصيل الفاتورة والأصناف في التطبيق'
                          : 'مرجع الخطة',
                      style: pw.TextStyle(font: font, fontSize: 9),
                      textAlign: pw.TextAlign.center,
                      textDirection: pw.TextDirection.rtl,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
    return pdf.save();
  }

  static Future<void> presentInstallmentPaymentReceipt(
    BuildContext context, {
    required InstallmentPlan plan,
    required int justPaidInstallmentId,
    Invoice? invoice,
    int? receiptInvoiceId,
    PrintSettingsData? printSettings,
  }) async {
    if (!context.mounted) return;
    final settings = await _effectivePrintSettings(context, printSettings);
    if (!context.mounted) return;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) {
          return Directionality(
            textDirection: ui.TextDirection.rtl,
            child: Scaffold(
              appBar: AppBar(title: const Text('إيصال تسديد قسط')),
              body: printing.PdfPreview(
                maxPageWidth: 720,
                initialPageFormat: settings.pdfPageFormat,
                canChangePageFormat: true,
                canChangeOrientation: false,
                allowPrinting: false,
                allowSharing: true,
                canDebug: false,
                actions: [
                  printing.PdfPreviewAction(
                    icon: const Icon(Icons.print_rounded),
                    onPressed: (c, b, f) => _safePrintAction(c, b, f),
                  ),
                ],
                pdfFileName:
                    'installment-receipt-${plan.id ?? justPaidInstallmentId}.pdf',
                onPrintError: (context, error) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'لم يتم العثور على طابعة متصلة بالجهاز. يرجى مراجعة توصيل الطابعة.',
                        style: TextStyle(fontFamily: 'NotoNaskhArabic'),
                      ),
                      backgroundColor: Colors.redAccent,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
                build: (() {
                  final cache = <String, Future<Uint8List>>{};
                  return (PdfPageFormat format) {
                    final key =
                        '${plan.id ?? justPaidInstallmentId}|$justPaidInstallmentId|${receiptInvoiceId ?? 0}|${format.width}x${format.height}|${format.marginLeft},${format.marginTop},${format.marginRight},${format.marginBottom}|${settings.hashCode}';
                    return cache.putIfAbsent(
                      key,
                      () => buildInstallmentPaymentReceiptBytes(
                        plan: plan,
                        justPaidInstallmentId: justPaidInstallmentId,
                        invoice: invoice,
                        receiptInvoiceId: receiptInvoiceId,
                        pageFormat: format,
                        settings: settings,
                      ),
                    );
                  };
                })(),
              ),
            ),
          );
        },
      ),
    );
  }

  /// إيصال بعد تسديد دفعة على ديون «آجل» (واجهة ديون العملاء).
  static Future<Uint8List> buildCustomerDebtPaymentReceiptBytes({
    required String customerDisplayName,
    int? customerId,
    required double amountApplied,
    required double debtBefore,
    required double debtAfter,
    required int paymentRowId,
    int? receiptInvoiceId,
    String? recordedByUserName,
    PdfPageFormat pageFormat = PdfPageFormat.a4,
    PrintSettingsData? settings,
  }) async {
    final s = settings ?? PrintSettingsData.defaults();
    final fonts = await _loadReceiptFonts();
    final font = fonts.regular;
    final fontBold = fonts.bold;
    final df = DateFormat('dd/MM/yyyy HH:mm', 'en_US');
    final now = DateTime.now();

    final qrPayload = customerId != null && customerId > 0
        ? CustomerDebtDeepLink.uriForCustomerId(customerId)
        : (receiptInvoiceId != null && receiptInvoiceId > 0
              ? InvoiceDeepLink.uriForInvoiceId(receiptInvoiceId)
              : 'تسديد دين آجل — ${_receiptSafe(customerDisplayName)}');

    final qrTitle = customerId != null && customerId > 0
        ? 'ملف العميل المدين'
        : 'تفاصيل السند';
    final qrSubtitle = customerId != null && customerId > 0
        ? 'تفاصيل الدين والدفعات'
        : (receiptInvoiceId != null && receiptInvoiceId > 0
              ? 'امسح لفتح تفاصيل سند التحصيل في التطبيق'
              : 'مرجع العملية');

    final invForBarcode = receiptInvoiceId ?? 0;
    final showDebtQr = s.receiptShowQr && qrPayload.isNotEmpty;

    final pdf = pw.Document();
    pdf.addPage(
      pw.Page(
        pageFormat: pageFormat,
        theme: pw.ThemeData.withFont(base: font, bold: fontBold),
        build: (context) {
          return pw.Padding(
            padding: const pw.EdgeInsets.all(28),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                ..._receiptStoreHeaderBlock(s, font: font, fontBold: fontBold),
                pw.Center(
                  child: pw.Text(
                    'إيصال تسديد دين آجل',
                    style: pw.TextStyle(font: fontBold, fontSize: 18),
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
                pw.SizedBox(height: 10),
                pw.Text(
                  'التاريخ والوقت: ${df.format(now)}',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'العميل: ${_receiptSafe(customerDisplayName.isEmpty ? 'عميل' : customerDisplayName)}',
                  style: pw.TextStyle(font: fontBold, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (customerId != null && customerId > 0)
                  pw.Text(
                    'مسجّل في العملاء: #$customerId',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                if (_receiptSafe(recordedByUserName).isNotEmpty)
                  pw.Text(
                    'سجّل العملية: ${_receiptSafe(recordedByUserName)}',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                pw.SizedBox(height: 8),
                pw.Divider(color: PdfColors.grey600),
                pw.SizedBox(height: 6),
                pw.Text(
                  'المبلغ المُسدَّد في هذه العملية: ${_iqd(amountApplied)} د.ع',
                  style: pw.TextStyle(font: fontBold, fontSize: 12),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'إجمالي الدين قبل التسديد: ${_iqd(debtBefore)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'المتبقي بعد التسديد: ${_iqd(debtAfter)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 8),
                pw.Text(
                  'تُوزَّع الدفعات تلقائياً على فواتير الآجل من الأقدم إلى الأحدث.',
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 9,
                    color: PdfColors.grey700,
                  ),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 10),
                pw.Text(
                  'سجل الدفعة: #$paymentRowId',
                  style: pw.TextStyle(font: font, fontSize: 10),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (receiptInvoiceId != null && receiptInvoiceId > 0)
                  pw.Text(
                    'سند القبض (قائمة الفواتير): #$receiptInvoiceId',
                    style: pw.TextStyle(font: fontBold, fontSize: 11),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                if (debtAfter < 1e-6) ...[
                  pw.SizedBox(height: 10),
                  pw.Text(
                    'اكتمل سداد دين الآجل لهذا العميل.',
                    style: pw.TextStyle(
                      font: fontBold,
                      fontSize: 11,
                      color: PdfColors.green800,
                    ),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ],
                if (_receiptSafe(s.footerExtra).isNotEmpty) ...[
                  pw.SizedBox(height: 10),
                  pw.Divider(thickness: 0.5, color: PdfColors.grey500),
                  pw.SizedBox(height: 6),
                  pw.Text(
                    _receiptSafe(s.footerExtra),
                    style: pw.TextStyle(font: font, fontSize: 9),
                    textAlign: pw.TextAlign.center,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ],
                ...SaleReceiptPdf._receiptCodesFooterRow(
                  font: font,
                  fontBold: fontBold,
                  secondaryPayload: qrPayload,
                  secondaryTitle: qrTitle,
                  secondarySubtitle: qrSubtitle,
                  showBarcode: s.receiptShowBarcode,
                  showSecondaryQr: showDebtQr,
                  barcodeInvoiceId: invForBarcode,
                ),
              ],
            ),
          );
        },
      ),
    );
    return pdf.save();
  }

  static Future<void> presentCustomerDebtPaymentReceipt(
    BuildContext context, {
    required String customerDisplayName,
    int? customerId,
    required double amountApplied,
    required double debtBefore,
    required double debtAfter,
    required int paymentRowId,
    int? receiptInvoiceId,
    String? recordedByUserName,
    PrintSettingsData? printSettings,
  }) async {
    if (!context.mounted) return;
    // المعرّف العالمي للسند حتى يحمله رمز الإيصال (لا يختلط بين الأجهزة).
    String? receiptGlobalId;
    if (receiptInvoiceId != null) {
      try {
        receiptGlobalId = (await DatabaseHelper().getInvoiceById(
          receiptInvoiceId,
        ))?.globalId;
      } catch (_) {}
      if (!context.mounted) return;
    }
    // طباعة تلقائية إن فعّلها المالك لقالب «تسديد دين» وكانت طابعة مربوطة.
    unawaited(
      ReceiptPrinter.autoPrintAfterSave(
        context,
        document: ReceiptBuilders.debtPayment(
          customerName: customerDisplayName,
          amountApplied: amountApplied,
          debtBefore: debtBefore,
          debtAfter: debtAfter,
          paymentRowId: paymentRowId,
          receiptInvoiceId: receiptInvoiceId,
          receiptInvoiceGlobalId: receiptGlobalId,
          recordedBy: recordedByUserName,
        ),
      ),
    );
    // صفحة عادية داخل التطبيق — ليست منبثقة ولا معاينة PDF تملأ الشاشة.
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => CustomerDebtPaymentReceiptScreen(
          customerDisplayName: customerDisplayName,
          customerId: customerId,
          amountApplied: amountApplied,
          debtBefore: debtBefore,
          debtAfter: debtAfter,
          paymentRowId: paymentRowId,
          receiptInvoiceId: receiptInvoiceId,
          receiptInvoiceGlobalId: receiptGlobalId,
          recordedByUserName: recordedByUserName,
        ),
      ),
    );
  }

  /// طباعة تلقائية صامتة عند النجاح — thermal LAN أو طابعة النظام.
  ///
  /// يُرجع `null` عند النجاح أو عند عدم وجود طابعة مُعدّة (تخطّي بدون خطأ).
  /// يُرجع رسالة عربية عند فشل الطباعة.
  static Future<String?> tryAutoPrintReceipt({
    required Invoice invoice,
    required double subtotalBeforeDiscount,
    PrintSettingsData? printSettings,
  }) async {
    final settings = await _effectivePrintSettings(null, printSettings);
    final isThermalPaper =
        settings.paperFormat == PrintPaperFormat.thermal58 ||
        settings.paperFormat == PrintPaperFormat.thermal80;

    final device = await _deviceThermalPrinter(settings);
    if (device != null) {
      final r = await _rasterPrint(invoice, settings, device);
      if (r.ok) return null;
      return r.message ?? 'تعذرت الطباعة الحرارية.';
    }
    if (settings.thermalEscPosEnabled &&
        isThermalPaper &&
        settings.thermalLanHost.trim().isNotEmpty) {
      // متصفح الويب: جسر الطباعة المحلي يستقبل البايتات كما هي.
      try {
        final payload = ThermalEscPosService.instance.buildReceiptBytes(
          invoice: invoice,
          subtotalBeforeDiscount: subtotalBeforeDiscount,
          settings: settings,
        );
        await ThermalNetworkPrinterService.instance.sendBytes(
          host: settings.thermalLanHost,
          port: settings.thermalLanPort,
          timeoutMs: settings.thermalLanTimeoutMs,
          payload: payload,
        );
        return null;
      } catch (e, st) {
        AppLogger.error('SaleReceiptPdf', 'silent thermal print failed', e, st);
        return 'تعذرت الطباعة الحرارية — تحقق من اتصال الطابعة بالشبكة'
            '${kIsWeb ? ' أو شغّل جسر الطباعة المحلي على جهاز الكاشير.' : '.'}';
      }
    }

    if (kIsWeb) {
      try {
        final bytes = await buildPdfBytes(
          invoice: invoice,
          subtotalBeforeDiscount: subtotalBeforeDiscount,
          pageFormat: settings.pdfPageFormat,
          settings: settings,
        );
        await printing.Printing.layoutPdf(
          onLayout: (_) => bytes,
          format: settings.pdfPageFormat,
        );
        return null;
      } catch (e, st) {
        AppLogger.error('SaleReceiptPdf', 'web layoutPdf failed', e, st);
        return 'تعذرت طباعة/حفظ PDF من المتصفح.';
      }
    }

    // أندرويد وiOS لا يدعمان الطباعة الصامتة على طابعة النظام؛ بلا طابعة
    // حرارية مربوطة نتخطى بصمت بدل رسالة خطأ بعد كل بيع.
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      return null;
    }
    try {
      final printers = await printing.Printing.listPrinters();
      if (printers.isEmpty) return null;

      final printer = printers.firstWhere(
        (p) => p.isDefault,
        orElse: () => printers.first,
      );
      final bytes = await buildPdfBytes(
        invoice: invoice,
        subtotalBeforeDiscount: subtotalBeforeDiscount,
        pageFormat: settings.pdfPageFormat,
        settings: settings,
      );
      await printing.Printing.directPrintPdf(
        printer: printer,
        onLayout: (_) => bytes,
        format: settings.pdfPageFormat,
      );
      return null;
    } catch (e, st) {
      AppLogger.error('SaleReceiptPdf', 'silent direct print failed', e, st);
      return 'تعذرت الطباعة المباشرة — راجع إعدادات الطابعة.';
    }
  }

  /// معاينة الإيصال مع طباعة ومشاركة.
  ///
  /// [fullScreen] عند `true`: صفحة كاملة (كالمعتاد بعد البيع) — يُفضَّل مع [BuildContext]
  /// من [MaterialApp.navigatorKey] بعد إغلاق شاشة البيع.
  ///
  /// [onOpenDetailsFromPdf] — زر اختياري في الشريط (مثلاً من قائمة الفواتير).
  static Future<void> presentReceipt(
    BuildContext context, {
    required Invoice invoice,
    required double subtotalBeforeDiscount,
    PrintSettingsData? printSettings,
    void Function(BuildContext pdfContext)? onOpenDetailsFromPdf,
    bool fullScreen = false,
  }) async {
    if (!context.mounted) return;
    final settings = await _effectivePrintSettings(context, printSettings);
    if (!context.mounted) return;
    final isThermalPaper =
        settings.paperFormat == PrintPaperFormat.thermal58 ||
        settings.paperFormat == PrintPaperFormat.thermal80;
    final device = await _deviceThermalPrinter(settings);
    if (settings.thermalEscPosEnabled && isThermalPaper && device != null) {
      final r = await _rasterPrint(invoice, settings, device);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            r.ok
                ? 'أُرسل الإيصال للطابعة الحرارية'
                : '${r.message} — سيتم فتح PDF كبديل.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      if (r.ok) return;
    }

    if (fullScreen) {
      final openDetails = onOpenDetailsFromPdf;
      await Navigator.of(context, rootNavigator: true).push<void>(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (ctx) {
            final w = MediaQuery.sizeOf(ctx).width;
            final maxPage = math.min(w - 16, 920.0).clamp(200.0, w);
            return Directionality(
              textDirection: ui.TextDirection.rtl,
              child: Scaffold(
                appBar: AppBar(
                  leading: IconButton(
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                  title: const Text('إيصال البيع'),
                  actions: [
                    IconButton(
                      icon: const Icon(Icons.print_outlined),
                      tooltip: 'طباعة على طابعة الجهاز',
                      onPressed: () => ReceiptPrinter.printWithFeedback(
                        ctx,
                        () => _receiptDocFor(invoice),
                      ),
                    ),
                    if (openDetails != null)
                      IconButton(
                        icon: const Icon(Icons.receipt_long_outlined),
                        tooltip: 'تفاصيل الفاتورة كاملة',
                        onPressed: () => openDetails(ctx),
                      ),
                  ],
                ),
                body: ColoredBox(
                  color: Theme.of(ctx).colorScheme.surface,
                  child: printing.PdfPreview(
                    padding: const EdgeInsets.all(8),
                    maxPageWidth: maxPage,
                    initialPageFormat: settings.pdfPageFormat,
                    canChangePageFormat: true,
                    canChangeOrientation: false,
                    allowPrinting: false,
                    allowSharing: true,
                    canDebug: false,
                    actions: [
                      printing.PdfPreviewAction(
                        icon: const Icon(Icons.print_rounded),
                        onPressed: (c, b, f) => _safePrintAction(c, b, f),
                      ),
                    ],
                    pdfFileName: 'receipt-${invoice.id ?? "sale"}.pdf',
                    onPrintError: (context, error) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'لم يتم العثور على طابعة متصلة بالجهاز. يرجى مراجعة توصيل الطابعة.',
                            style: TextStyle(fontFamily: 'NotoNaskhArabic'),
                          ),
                          backgroundColor: Colors.redAccent,
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    },
                    build: (() {
                      final cache = <String, Future<Uint8List>>{};
                      return (PdfPageFormat format) {
                        final key =
                            '${invoice.id ?? "sale"}|${format.width}x${format.height}|${format.marginLeft},${format.marginTop},${format.marginRight},${format.marginBottom}|${settings.hashCode}';
                        return cache.putIfAbsent(
                          key,
                          () => buildPdfBytes(
                            invoice: invoice,
                            subtotalBeforeDiscount: subtotalBeforeDiscount,
                            pageFormat: format,
                            settings: settings,
                          ),
                        );
                      };
                    })(),
                  ),
                ),
              ),
            );
          },
        ),
      );
      return;
    }

    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: true,
      builder: (dialogContext) {
        final mq = MediaQuery.of(dialogContext);
        final sz = mq.size;
        final maxW = math.min(620.0, sz.width - 20).clamp(260.0, sz.width);
        final maxH = math
            .min(sz.height * 0.88, 720.0)
            .clamp(280.0, sz.height - 24);
        final openDetails = onOpenDetailsFromPdf;

        return Directionality(
          textDirection: ui.TextDirection.rtl,
          child: Dialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 18,
            ),
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(10)),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: maxW,
              height: maxH,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Material(
                    color: AppTheme.primaryColor,
                    child: SizedBox(
                      height: 48,
                      child: Row(
                        children: [
                          IconButton(
                            icon: const Icon(
                              Icons.close_rounded,
                              color: Colors.white,
                            ),
                            tooltip: 'إغلاق',
                            onPressed: () => Navigator.of(dialogContext).pop(),
                          ),
                          const Expanded(
                            child: Text(
                              'إيصال البيع',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 16,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(
                              Icons.print_outlined,
                              color: Colors.white,
                            ),
                            tooltip: 'طباعة على طابعة الجهاز',
                            onPressed: () => ReceiptPrinter.printWithFeedback(
                              dialogContext,
                              () => _receiptDocFor(invoice),
                            ),
                          ),
                          if (openDetails != null)
                            IconButton(
                              icon: const Icon(
                                Icons.receipt_long_outlined,
                                color: Colors.white,
                              ),
                              tooltip: 'تفاصيل الفاتورة كاملة',
                              onPressed: () => openDetails(dialogContext),
                            )
                          else
                            const SizedBox(width: 48),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: ColoredBox(
                      color: Theme.of(dialogContext).colorScheme.surface,
                      child: printing.PdfPreview(
                        padding: const EdgeInsets.all(6),
                        maxPageWidth: maxW - 16,
                        initialPageFormat: settings.pdfPageFormat,
                        canChangePageFormat: true,
                        canChangeOrientation: false,
                        allowPrinting: false,
                        allowSharing: true,
                        canDebug: false,
                        actions: [
                          printing.PdfPreviewAction(
                            icon: const Icon(Icons.print_rounded),
                            onPressed: (c, b, f) => _safePrintAction(c, b, f),
                          ),
                        ],
                        pdfFileName: 'receipt-${invoice.id ?? "sale"}.pdf',
                        onPrintError: (context, error) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'لم يتم العثور على طابعة متصلة بالجهاز. يرجى مراجعة توصيل الطابعة.',
                                style: TextStyle(fontFamily: 'NotoNaskhArabic'),
                              ),
                              backgroundColor: Colors.redAccent,
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        },
                        build: (format) => buildPdfBytes(
                          invoice: invoice,
                          subtotalBeforeDiscount: subtotalBeforeDiscount,
                          pageFormat: format,
                          settings: settings,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static Future<Uint8List> buildSupplierPaymentReceiptBytes({
    required String supplierDisplayName,
    required double amountPaid,
    required double payableBefore,
    required double payableAfter,
    required int payoutRowId,
    required int receiptInvoiceId,
    required bool affectsCash,
    String? note,
    String? recordedByUserName,
    PdfPageFormat pageFormat = PdfPageFormat.a4,
    PrintSettingsData? settings,
  }) async {
    final s = settings ?? PrintSettingsData.defaults();
    final fonts = await _loadReceiptFonts();
    final font = fonts.regular;
    final fontBold = fonts.bold;
    final df = DateFormat('dd/MM/yyyy HH:mm', 'en_US');
    final now = DateTime.now();

    final qrPayload = InvoiceDeepLink.uriForInvoiceId(receiptInvoiceId);

    final pdf = pw.Document();
    pdf.addPage(
      pw.Page(
        pageFormat: pageFormat,
        theme: pw.ThemeData.withFont(base: font, bold: fontBold),
        build: (context) {
          return pw.Padding(
            padding: const pw.EdgeInsets.all(28),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                ..._receiptStoreHeaderBlock(s, font: font, fontBold: fontBold),
                pw.Center(
                  child: pw.Text(
                    'إيصال دفع مورد',
                    style: pw.TextStyle(font: fontBold, fontSize: 18),
                    textDirection: pw.TextDirection.rtl,
                  ),
                ),
                pw.SizedBox(height: 10),
                pw.Text(
                  'التاريخ والوقت: ${df.format(now)}',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'المورد: ${_receiptSafe(supplierDisplayName.isEmpty ? 'مورد' : supplierDisplayName)}',
                  style: pw.TextStyle(font: fontBold, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (_receiptSafe(recordedByUserName).isNotEmpty)
                  pw.Text(
                    'سجّل العملية: ${_receiptSafe(recordedByUserName)}',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                pw.SizedBox(height: 8),
                pw.Divider(color: PdfColors.grey600),
                pw.SizedBox(height: 6),
                pw.Text(
                  'المبلغ المدفوع: ${_iqd(amountPaid)} د.ع',
                  style: pw.TextStyle(font: fontBold, fontSize: 12),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'الذمة قبل الدفعة: ${_iqd(payableBefore)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'الذمة بعد الدفعة: ${_iqd(payableAfter)} د.ع',
                  style: pw.TextStyle(font: font, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  affectsCash
                      ? 'تم خصم المبلغ من الصندوق.'
                      : 'لم يُخصم من الصندوق (دفع خارج النظام أو بنكي).',
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 10,
                    color: PdfColors.grey800,
                  ),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                if (_receiptSafe(note).isNotEmpty) ...[
                  pw.SizedBox(height: 6),
                  pw.Text(
                    'ملاحظة: ${_receiptSafe(note)}',
                    style: pw.TextStyle(font: font, fontSize: 10),
                    textAlign: pw.TextAlign.right,
                    textDirection: pw.TextDirection.rtl,
                  ),
                ],
                pw.SizedBox(height: 10),
                pw.Text(
                  'سجل الدفعة: #$payoutRowId',
                  style: pw.TextStyle(font: font, fontSize: 10),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.Text(
                  'سند القائمة (فواتير): #$receiptInvoiceId',
                  style: pw.TextStyle(font: fontBold, fontSize: 11),
                  textAlign: pw.TextAlign.right,
                  textDirection: pw.TextDirection.rtl,
                ),
                pw.SizedBox(height: 16),
                if (s.receiptShowQr) ...[
                  pw.Center(
                    child: pw.BarcodeWidget(
                      barcode: bc.Barcode.qrCode(),
                      data: qrPayload,
                      width: 110,
                      height: 110,
                      drawText: false,
                    ),
                  ),
                  pw.SizedBox(height: 6),
                  pw.Center(
                    child: pw.Text(
                      'امسح لفتح تفاصيل السند في التطبيق',
                      style: pw.TextStyle(font: font, fontSize: 9),
                      textAlign: pw.TextAlign.center,
                      textDirection: pw.TextDirection.rtl,
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
    return pdf.save();
  }

  static Future<void> presentSupplierPaymentReceipt(
    BuildContext context, {
    required String supplierDisplayName,
    required double amountPaid,
    required double payableBefore,
    required double payableAfter,
    required int payoutRowId,
    required int receiptInvoiceId,
    required bool affectsCash,
    String? note,
    String? recordedByUserName,
    PrintSettingsData? printSettings,
  }) async {
    if (!context.mounted) return;
    final settings = await _effectivePrintSettings(context, printSettings);
    if (!context.mounted) return;
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) {
          return Directionality(
            textDirection: ui.TextDirection.rtl,
            child: Scaffold(
              appBar: AppBar(title: const Text('إيصال دفع مورد')),
              body: printing.PdfPreview(
                maxPageWidth: 720,
                initialPageFormat: settings.pdfPageFormat,
                canChangePageFormat: true,
                canChangeOrientation: false,
                allowPrinting: false,
                allowSharing: true,
                canDebug: false,
                actions: [
                  printing.PdfPreviewAction(
                    icon: const Icon(Icons.print_rounded),
                    onPressed: (c, b, f) => _safePrintAction(c, b, f),
                  ),
                ],
                pdfFileName:
                    'supplier-payment-$payoutRowId-$receiptInvoiceId.pdf',
                onPrintError: (context, error) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        'لم يتم العثور على طابعة متصلة بالجهاز. يرجى مراجعة توصيل الطابعة.',
                        style: TextStyle(fontFamily: 'NotoNaskhArabic'),
                      ),
                      backgroundColor: Colors.redAccent,
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                },
                build: (() {
                  final cache = <String, Future<Uint8List>>{};
                  return (PdfPageFormat format) {
                    final key =
                        '$payoutRowId|$receiptInvoiceId|${format.width}x${format.height}|${format.marginLeft},${format.marginTop},${format.marginRight},${format.marginBottom}|${settings.hashCode}';
                    return cache.putIfAbsent(
                      key,
                      () => buildSupplierPaymentReceiptBytes(
                        supplierDisplayName: supplierDisplayName,
                        amountPaid: amountPaid,
                        payableBefore: payableBefore,
                        payableAfter: payableAfter,
                        payoutRowId: payoutRowId,
                        receiptInvoiceId: receiptInvoiceId,
                        affectsCash: affectsCash,
                        note: note,
                        recordedByUserName: recordedByUserName,
                        pageFormat: format,
                        settings: settings,
                      ),
                    );
                  };
                })(),
              ),
            ),
          );
        },
      ),
    );
  }

  static Future<void> _safePrintAction(
    BuildContext context,
    FutureOr<Uint8List> Function(PdfPageFormat) buildPdf,
    PdfPageFormat pageFormat,
  ) async {
    final scaffoldMsg = ScaffoldMessenger.of(context);
    try {
      final printers = await printing.Printing.listPrinters();
      if (printers.isEmpty) {
        scaffoldMsg.showSnackBar(
          const SnackBar(
            content: Text(
              'لم يتم العثور على أي طابعة متصلة بالجهاز. يرجى توصيل طابعة للمتابعة.',
              style: TextStyle(fontFamily: 'NotoNaskhArabic'),
            ),
            backgroundColor: Colors.redAccent,
            behavior: SnackBarBehavior.floating,
          ),
        );
        return;
      }

      final printer = printers.firstWhere(
        (p) => p.isDefault,
        orElse: () => printers.first,
      );

      final bytes = await buildPdf(pageFormat);

      await printing.Printing.directPrintPdf(
        printer: printer,
        onLayout: (_) => bytes,
        format: pageFormat,
      );
    } catch (e) {
      scaffoldMsg.showSnackBar(
        const SnackBar(
          content: Text(
            'تعذر تشغيل الطباعة المباشرة. يرجى مراجعة إعدادات جهاز الطباعة لديك.',
            style: TextStyle(fontFamily: 'NotoNaskhArabic'),
          ),
          backgroundColor: Colors.redAccent,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }
}
