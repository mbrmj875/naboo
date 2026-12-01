import 'package:flutter/material.dart';

import '../services/database_helper.dart';
import '../utils/app_logger.dart';
import '../utils/sale_receipt_pdf.dart';
import '../widgets/invoice_detail_sheet.dart';
import 'invoice_receipt_screen.dart';
import 'receipt_builders.dart';

/// يفتح إيصال فاتورة محفوظة بالقالب المختار، كما يُطبع بعد الحفظ:
/// غيار زيت أو غسيل أو بيع مباشر أو استرجاع أو سند بإيصال نوع العمل، وغير ذلك
/// بإيصال البيع (PDF). منه يطبع المالك أو يشارك صورة أو PDF أو رابطاً.
///
/// يُستدعى من نافذة تفاصيل الفاتورة، فتصير إعادة طباعة أي فاتورة قديمة
/// ممكنة من كل مكان تُفتح فيه (المبيعات، الديون، العملاء)، لا من قائمة
/// الفواتير وحدها.
Future<void> openInvoiceReceipt(
  BuildContext context,
  DatabaseHelper db,
  int invoiceId,
) async {
  final full = await db.getInvoiceById(invoiceId);
  if (!context.mounted) return;
  if (full == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('الفاتورة غير موجودة')),
    );
    return;
  }
  Map<String, dynamic>? order;
  try {
    order = await ReceiptBuilders.linkedOrder(invoiceId);
  } catch (e, st) {
    AppLogger.error('InvoiceReceipt', 'تعذّر جلب بطاقة الخدمة للفاتورة', e, st);
  }
  final balanceFils = await ReceiptBuilders.accountBalanceFilsFor(full);
  final settled = await ReceiptBuilders.cardDebtPaymentFor(order);
  if (!context.mounted) return;
  // من الإيصال تُفتح التفاصيل بلا زر «الإيصال» حتى لا تتكدّس الصفحات.
  void details(BuildContext c) =>
      showInvoiceDetailSheet(c, db, invoiceId, showReceiptButton: false);
  // السندات (دفع مورد، تحصيل دين، تسديد قسط) بقالبها وعنوانها، لا «إيصال بيع».
  if (ReceiptBuilders.kindOf(full, order: order).isWorkSpecific ||
      ReceiptBuilders.isVoucher(full)) {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => InvoiceReceiptScreen(
          document: ReceiptBuilders.fromInvoice(
            full,
            order: order,
            accountBalanceFils: balanceFils,
            cardDebtPayment: settled,
          ),
          onOpenDetails: details,
        ),
      ),
    );
    return;
  }
  final subtotal = full.items.fold<double>(0, (s, e) => s + e.total);
  try {
    await SaleReceiptPdf.presentReceipt(
      context,
      invoice: full,
      subtotalBeforeDiscount: subtotal,
      onOpenDetailsFromPdf: details,
    );
  } catch (e, st) {
    AppLogger.error('InvoiceReceipt', 'فشل عرض إيصال PDF', e, st);
  }
}
