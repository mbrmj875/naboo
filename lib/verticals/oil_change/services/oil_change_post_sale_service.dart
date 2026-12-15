import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../../models/invoice.dart';
import '../../../owner/services/business_audit_log_service.dart';
import '../../../services/cloud_sync_service.dart';
import '../../../services/database_helper.dart';
import '../../../services/paid_card_lock.dart';
import '../../../services/sale_debt_caps_validator.dart';
import '../../../services/service_orders_sql_ops.dart';
import '../../../services/stock/stock_engine.dart';
import '../../../services/sync_safety.dart';
import '../../../services/tenant_context_service.dart';
import '../../../utils/app_logger.dart';
import '../../../utils/invoice_validation.dart';
import '../../../utils/iqd_money.dart';
import '../../../utils/iraqi_currency_format.dart';
import '../utils/oil_change_filter_format.dart';
import 'card_wash_order_sync.dart';
import 'oil_change_invoice_builder.dart';
import '../../../printing/public_car.dart';
import 'oil_change_orders_repository.dart';
import 'oil_change_stock_service.dart';
import 'oil_change_whatsapp_outbox.dart';

/// بند مخزون صُرف على بطاقة، يُسأل عنه عند إرجاع فاتورتها (ع-16، ق-14).
class CardStockReturnLine {
  CardStockReturnLine({
    required this.voucherId,
    required this.productId,
    required this.name,
    required this.qty,
    required this.warehouseId,
    required this.unitCostIqd,
    required this.isFilter,
    required this.alreadyReturned,
  }) : returnToStock = isFilter && !alreadyReturned;

  final int voucherId;
  final int productId;
  final String name;
  final double qty;
  final int warehouseId;
  final double unitCostIqd;
  final bool isFilter;
  final bool alreadyReturned;

  /// اختيار الموظف. الافتراضي: الفلتر يرجع، والزيت والهيدروليك لا.
  bool returnToStock;
}

/// فشل تعديل/إبطال بطاقة مفوترة — رسالة عربية للمستخدم.
class OilChangePostSaleException implements Exception {
  OilChangePostSaleException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// نتيجة تعديل فاتورة مرتبطة ببطاقة غيار.
class OilChangeAmendResult {
  const OilChangeAmendResult({
    required this.invoiceId,
    required this.totalFils,
    required this.cashFils,
  });

  final int invoiceId;
  final int totalFils;
  final int cashFils;
}

/// تعديل/إبطال بطاقة غيار مكتملة مع الفاتورة والصندوق في مكانهما.
class OilChangePostSaleService {
  OilChangePostSaleService._();
  static final OilChangePostSaleService instance = OilChangePostSaleService._();

  final DatabaseHelper _db = DatabaseHelper();

  Future<int> _tenantId() async {
    final t = TenantContextService.instance;
    if (!t.loaded) await t.load();
    return t.requireActiveTenantId();
  }

  /// تعديل الفاتورة والصندوق لنفس المعرّفات بعد تحديث صف البطاقة.
  ///
  /// [originalCardAdvanceFils]: المدفوع على البطاقة عند البيع (قبل التعديل).
  /// إن مُرِّر يُسمح بالتعديل بعد تسديد العميل من دين هذه الفاتورة: ما سدّده
  /// بعد البيع يبقى محسوباً له ويُعاد حساب المتبقي. بدونه يبقى المنع القديم.
  Future<OilChangeAmendResult> amendFromOrder({
    required int orderId,
    String? actorUsername,
    int? actorUserId,
    int? originalCardAdvanceFils,
  }) async {
    if (orderId <= 0) {
      throw OilChangePostSaleException('معرّف البطاقة غير صالح.');
    }

    final order = await OilChangeOrdersRepository.instance.getOilChangeOrderById(
      orderId,
    );
    if (order == null) {
      throw OilChangePostSaleException('البطاقة غير موجودة.');
    }

    final invoiceId = (order['invoiceId'] as num?)?.toInt() ?? 0;
    if (invoiceId <= 0) {
      throw OilChangePostSaleException('البطاقة غير مربوطة بفاتورة.');
    }

    final existing = await _db.getInvoiceById(invoiceId);
    if (existing == null) {
      throw OilChangePostSaleException('الفاتورة المرتبطة غير موجودة.');
    }
    if (existing.isReturned) {
      throw OilChangePostSaleException('لا يمكن تعديل فاتورة مرتجعة.');
    }
    if (await PaidCardLock.isLocked(await _db.database, invoiceId)) {
      throw OilChangePostSaleException(PaidCardLock.message);
    }

    await _assertNoBlockingDebtActivity(
      invoice: existing,
      invoiceId: invoiceId,
      allowDebtPayments: originalCardAdvanceFils != null,
    );

    // ما سُدِّد من دين هذه الفاتورة بعد البيع (التسديد يرفع «المدفوع» في
    // الفاتورة وحدها، لا في البطاقة).
    final existingCredit = existing.type == InvoiceType.credit ||
        existing.type == InvoiceType.installment;
    final int paidLaterFils = existingCredit && originalCardAdvanceFils != null
        ? max(0, IqdMoney.toFils(existing.advancePayment) -
            max(0, originalCardAdvanceFils))
        : 0;

    final items = await OilChangeInvoiceBuilder.buildItems(
      order,
      keepLinesWithDiscount: true,
    );
    if (items.isEmpty) {
      throw OilChangePostSaleException(
        'لا توجد بنود بيع — أضف خدمة أو زيت أو فلتر بسعر قبل الحفظ.',
      );
    }

    final orderTotalFils = OilChangeInvoiceBuilder.orderTotalFils(order);
    final linesTotalFils = OilChangeInvoiceBuilder.itemsTotalFils(items);
    final totalFils = orderTotalFils > 0 ? orderTotalFils : linesTotalFils;
    if (totalFils <= 0) {
      throw OilChangePostSaleException('إجمالي البطاقة صفر — لا يمكن حفظ الفاتورة.');
    }

    // المدفوع عند البيع (من البطاقة) — هو ما دخل الصندوق مع الفاتورة.
    var saleAdvanceFils = (order['advancePaymentFils'] as num?)?.toInt() ?? 0;
    if (saleAdvanceFils < 0) saleAdvanceFils = 0;
    if (saleAdvanceFils > totalFils) saleAdvanceFils = totalFils;

    final paidAllFils = saleAdvanceFils + paidLaterFils;
    if (paidAllFils > totalFils + 500) {
      String f(int v) => IraqiCurrencyFormat.formatIqd(IqdMoney.fromFils(v));
      throw OilChangePostSaleException(
        'سدّد العميل ${f(paidLaterFils)} من دين هذه البطاقة بعد البيع، '
        'فصار ما دفعه كله ${f(paidAllFils)}، وهو أكثر من الإجمالي الجديد '
        '${f(totalFils)}. خفّض «المستلم» في البطاقة أو ارفع الإجمالي.',
      );
    }

    final advanceFils = min(paidAllFils, totalFils);
    final remainderFils = totalFils - advanceFils;
    // فاتورة آجلة سُدِّد منها تبقى آجلة ولو صار متبقيها صفراً.
    final isCredit = totalFils - saleAdvanceFils > 500 || paidLaterFils > 0;

    final custName = (order['customerNameSnapshot'] ?? '').toString().trim();
    if (custName.isEmpty) {
      throw OilChangePostSaleException('اسم العميل مطلوب.');
    }

    var customerId = (order['customerId'] as num?)?.toInt();
    if (customerId == null || customerId <= 0) {
      customerId = await _db.tryResolveCustomerIdByExactName(custName);
    }

    if (isCredit && (customerId == null || customerId <= 0)) {
      throw OilChangePostSaleException(
        'لتسجيل المتبقي كدين: اختر عميلاً مسجّلاً من القائمة.',
      );
    }

    if (remainderFils > 500) {
      final err = await SaleDebtCapsValidator.validate(
        customerId: customerId,
        customerName: custName,
        remainderFils: remainderFils,
        db: _db,
      );
      if (err != null) throw OilChangePostSaleException(err);
    }

    final totalD = IqdMoney.fromFils(totalFils);
    final advanceD = IqdMoney.fromFils(advanceFils);
    // المبلغ المتفق عليه أقل من البنود: الفرق خصم على الفاتورة، والبنود تبقى
    // بأرقام منتجاتها فيُخصم المخزون.
    final discountD = IqdMoney.fromFils(
      OilChangeInvoiceBuilder.discountFilsFor(order, items),
    );
    final draft = Invoice(
      id: invoiceId,
      customerName: custName,
      date: existing.date,
      type: isCredit ? InvoiceType.credit : InvoiceType.cash,
      items: items,
      discount: discountD,
      tax: 0,
      advancePayment: advanceD,
      total: totalD,
      customerId: customerId,
      createdByUserName: existing.createdByUserName,
      workShiftId: existing.workShiftId,
    );

    final balance = validateInvoiceBalance(draft);
    if (!balance.isValid) {
      throw OilChangePostSaleException(
        balance.errorMessage ?? 'الفاتورة غير متوازنة',
      );
    }

    final oldTotalFils = IqdMoney.toFils(existing.total);
    // التسديد اللاحق له سند قبض وقيد صندوق خاصان؛ قيد الفاتورة نفسها يبقى
    // ما دُفع عند البيع فلا يُحسب التسديد مرتين.
    final int oldCashFils =
        IqdMoney.toFils(_cashAmountForInvoice(existing)) - paidLaterFils;
    final newCashFils =
        IqdMoney.toFils(_cashAmountForInvoice(draft)) - paidLaterFils;
    final plate = (order['deviceSerial'] ?? '').toString().trim();
    final tenantId = await _tenantId();
    final db = await _db.database;

    try {
      await db.transaction((txn) async {
        await _restoreInvoiceItemStock(txn, existing.items);
        await txn.delete(
          'invoice_items',
          where: 'invoiceId = ?',
          whereArgs: [invoiceId],
        );
        await _insertInvoiceItems(
          txn,
          invoiceId: invoiceId,
          invoiceGlobalId: await _invoiceGlobalId(txn, invoiceId),
          invoiceDateIso: existing.date.toIso8601String(),
          items: items,
        );
        await _deductInvoiceItemStock(txn, items);

        final nowIso = DateTime.now().toUtc().toIso8601String();
        await txn.update(
          'invoices',
          {
            'customerName': custName,
            'type': draft.type.index,
            'discount': 0,
            'discountFils': 0,
            'tax': 0,
            'taxFils': 0,
            'advancePayment': advanceD,
            'advancePaymentFils': advanceFils,
            'total': totalD,
            'totalFils': totalFils,
            'customerId': customerId,
            'updatedAt': nowIso,
          },
          where: 'id = ? AND tenantId = ? AND deleted_at IS NULL',
          whereArgs: [invoiceId, tenantId],
        );

        await _syncCashLedgerForInvoice(
          txn,
          tenantId: tenantId,
          invoiceId: invoiceId,
          invoice: draft,
          cashAmount: IqdMoney.fromFils(newCashFils),
          workShiftId: existing.workShiftId,
        );

        await ServiceOrdersSqlOps.updateServiceOrderById(
          txn,
          tenantId,
          id: orderId,
          values: {
            'status': 'delivered',
            'invoiceId': invoiceId,
            'updatedAt': nowIso,
          },
        );
      });
    } on OilChangePostSaleException {
      rethrow;
    } catch (e, st) {
      AppLogger.error('oil_post_sale', 'amend failed', e, st);
      throw OilChangePostSaleException('تعذّر تعديل الفاتورة والصندوق.');
    }

    await BusinessAuditLogService.instance.record(
      eventType: 'oil_change_amended',
      entityType: 'service_order',
      entityId: '$orderId',
      userId: actorUserId,
      username: actorUsername,
      oldValueJson: jsonEncode({
        'invoiceId': invoiceId,
        'totalFils': oldTotalFils,
        'cashFils': oldCashFils,
        'customerName': existing.customerName,
      }),
      newValueJson: jsonEncode({
        'invoiceId': invoiceId,
        'totalFils': totalFils,
        'cashFils': newCashFils,
        'customerName': custName,
        'plate': plate,
        if (paidLaterFils > 0) 'paidAfterSaleFils': paidLaterFils,
      }),
    );

    CloudSyncService.instance.scheduleSyncSoon();
    return OilChangeAmendResult(
      invoiceId: invoiceId,
      totalFils: totalFils,
      cashFils: newCashFils,
    );
  }

  /// إبطال بطاقة مكتملة: بطاقة + فاتورة + صندوق + مخزون البنود/السندات.
  Future<void> voidOrder({
    required int orderId,
    String? actorUsername,
    int? actorUserId,
  }) async {
    if (orderId <= 0) {
      throw OilChangePostSaleException('معرّف البطاقة غير صالح.');
    }

    final order = await OilChangeOrdersRepository.instance.getOilChangeOrderById(
      orderId,
    );
    if (order == null) {
      throw OilChangePostSaleException('البطاقة غير موجودة.');
    }

    final invoiceId = (order['invoiceId'] as num?)?.toInt() ?? 0;
    if (invoiceId <= 0) {
      throw OilChangePostSaleException('البطاقة غير مربوطة بفاتورة.');
    }

    final existing = await _db.getInvoiceById(invoiceId);
    if (existing == null) {
      throw OilChangePostSaleException('الفاتورة المرتبطة غير موجودة.');
    }
    if (existing.isReturned) {
      throw OilChangePostSaleException('الفاتورة مرتجعة مسبقاً.');
    }
    if (await PaidCardLock.isLocked(await _db.database, invoiceId)) {
      throw OilChangePostSaleException(PaidCardLock.message);
    }

    await _assertNoBlockingDebtActivity(
      invoice: existing,
      invoiceId: invoiceId,
    );

    final oldTotalFils = IqdMoney.toFils(existing.total);
    final oldCashFils = IqdMoney.toFils(_cashAmountForInvoice(existing));
    final custName = existing.customerName;
    final plate = (order['deviceSerial'] ?? '').toString().trim();
    final tenantId = await _tenantId();

    // ع-17: إرجاع المخزون داخل معاملة الإلغاء نفسها. إن تعذّر إرجاع أي صرف
    // لا يُلغى شيء، ويظهر السبب.
    final stockLines = await _linkedStockLines(order);

    final db = await _db.database;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    try {
      await db.transaction((txn) async {
        for (final l in stockLines) {
          await OilChangeStockService.instance.returnVoucherLineInTxn(
            txn,
            tenantId: tenantId,
            orderId: orderId,
            stockVoucherId: l.$1,
            line: l.$2,
          );
        }
        await StockEngine.withContext(
          txn,
          StockMoveContext(
            kind: StockMoveKind.cardReturn,
            ref: 'card:$orderId',
            actor: actorUsername,
          ),
          () => _restoreInvoiceItemStock(txn, existing.items),
        );

        await txn.update(
          'cash_ledger',
          {'deleted_at': nowIso, 'updatedAt': nowIso},
          where:
              'invoiceId = ? AND tenantId = ? AND deleted_at IS NULL',
          whereArgs: [invoiceId, tenantId],
        );

        await txn.update(
          'invoices',
          {'deleted_at': nowIso, 'updatedAt': nowIso},
          where: 'id = ? AND tenantId = ? AND deleted_at IS NULL',
          whereArgs: [invoiceId, tenantId],
        );

        final n = await ServiceOrdersSqlOps.softDeleteServiceOrderById(
          txn,
          tenantId,
          id: orderId,
          nowIso: nowIso,
        );
        if (n <= 0) {
          throw OilChangePostSaleException('تعذّر إخفاء البطاقة من السجل.');
        }
      });
    } on OilChangePostSaleException {
      rethrow;
    } catch (e, st) {
      AppLogger.error('oil_post_sale', 'void failed', e, st);
      throw OilChangePostSaleException('تعذّر حذف البطاقة وإبطال الفاتورة.');
    }

    await OilChangeWhatsappOutbox.instance.discardPendingForOrder(orderId);

    await BusinessAuditLogService.instance.record(
      eventType: 'oil_change_voided',
      entityType: 'service_order',
      entityId: '$orderId',
      userId: actorUserId,
      username: actorUsername,
      oldValueJson: jsonEncode({
        'invoiceId': invoiceId,
        'totalFils': oldTotalFils,
        'cashFils': oldCashFils,
        'customerName': custName,
        'plate': plate,
      }),
      newValueJson: jsonEncode({
        'invoiceId': invoiceId,
        'voided': true,
        'customerName': custName,
        'plate': plate,
      }),
    );

    // الغسلة المرتبطة بالبطاقة تخرج من سجل الغسيل وتقريره معها.
    await CardWashOrderSync.instance.syncForCardId(orderId);
    CloudSyncService.instance.scheduleSyncSoon();
    // سجل السيارة على naboo.fun/c (إن كان لها ملصق) يُسقط الزيارة الملغاة.
    unawaited(CarPublicLinks.refreshForOrder(orderId));
  }

  /// بنود المخزون المصروفة على البطاقة المربوطة بالفاتورة [invoiceId]، أو
  /// قائمة فارغة إن لم تكن فاتورة بطاقة.
  Future<List<CardStockReturnLine>> cardStockLinesForInvoice(
    int invoiceId,
  ) async {
    final db = await _db.database;
    final rows = await db.query(
      'service_orders',
      columns: ['id'],
      where: 'invoiceId = ? AND deletedAt IS NULL',
      whereArgs: [invoiceId],
      limit: 1,
    );
    if (rows.isEmpty) return const [];
    final order = await OilChangeOrdersRepository.instance
        .getOilChangeOrderById((rows.first['id'] as num).toInt());
    if (order == null) return const [];
    final filterVouchers = {
      for (final line in oilFilterLinesDataFromRow(order))
        if ((line.stockVoucherId ?? 0) > 0) line.stockVoucherId!,
    };
    final linked = await _linkedStockLines(order);
    final out = <CardStockReturnLine>[];
    for (final (vid, l) in linked) {
      final p = await db.query('products',
          columns: ['name'], where: 'id = ?', whereArgs: [l.productId]);
      final done = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM stock_vouchers WHERE voucherType = 'in' "
        "AND sourceType IN ('oil_change_return', 'oil_card_invoice_return') "
        'AND notes LIKE ?',
        ['%(سند صرف #$vid)%'],
      );
      out.add(CardStockReturnLine(
        voucherId: vid,
        productId: l.productId,
        name: p.isEmpty ? 'صنف #${l.productId}' : (p.first['name'] ?? '').toString(),
        qty: l.liters,
        warehouseId: l.warehouseId,
        unitCostIqd: l.unitCostIqd,
        isFilter: filterVouchers.contains(vid),
        alreadyReturned: ((done.first['c'] as num?)?.toInt() ?? 0) > 0,
      ));
    }
    return out;
  }

  /// يُرجع إلى المخزون البنود التي اختارها الموظف بعد حفظ المرتجع، في معاملة
  /// واحدة. البند الذي رجع من قبل لا يتكرر.
  Future<int> returnCardStockLines({
    required int invoiceId,
    required int returnInvoiceId,
    required List<CardStockReturnLine> lines,
  }) async {
    final chosen =
        lines.where((l) => l.returnToStock && !l.alreadyReturned).toList();
    if (chosen.isEmpty) return 0;
    final db = await _db.database;
    final orderRow = await db.query('service_orders',
        columns: ['id'], where: 'invoiceId = ?', whereArgs: [invoiceId]);
    final orderId =
        orderRow.isEmpty ? 0 : (orderRow.first['id'] as num).toInt();
    final tenantId = await _tenantId();
    await db.transaction((txn) async {
      for (final l in chosen) {
        await OilChangeStockService.instance.returnVoucherLineInTxn(
          txn,
          tenantId: tenantId,
          orderId: orderId,
          stockVoucherId: l.voucherId,
          line: (
            productId: l.productId,
            liters: l.qty,
            warehouseId: l.warehouseId,
            unitCostIqd: l.unitCostIqd,
          ),
          reason: 'مرتجع فاتورة البطاقة #$invoiceId (مرتجع #$returnInvoiceId)',
          sourceType: 'oil_card_invoice_return',
        );
      }
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return chosen.length;
  }

  Future<void> _assertNoBlockingDebtActivity({
    required Invoice invoice,
    required int invoiceId,
    bool allowDebtPayments = false,
  }) async {
    final db = await _db.database;
    final tenantId = await _tenantId();

    final returns = await db.rawQuery(
      '''
      SELECT COUNT(*) AS c FROM invoices
      WHERE originalInvoiceId = ?
        AND tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 1
      ''',
      [invoiceId, tenantId],
    );
    final retCount = (returns.first['c'] as num?)?.toInt() ?? 0;
    if (retCount > 0) {
      throw OilChangePostSaleException(
        'هذه الفاتورة لها مرتجع مسجّل — راجع المرتجعات قبل التعديل أو الحذف.',
      );
    }

    final isCredit = invoice.type == InvoiceType.credit ||
        invoice.type == InvoiceType.installment;
    final customerId = invoice.customerId;
    if (!isCredit || customerId == null || customerId <= 0) return;
    if (allowDebtPayments) return;

    final payments = await db.rawQuery(
      '''
      SELECT COUNT(*) AS c FROM customer_debt_payments
      WHERE customerId = ?
        AND tenantId = ?
        AND createdAt >= ?
        AND voidedAt IS NULL
      ''',
      // التسديد يُحفظ بتوقيت UTC والفاتورة بالمحلي: المقارنة بالتوقيت نفسه.
      [customerId, tenantId, invoice.date.toUtc().toIso8601String()],
    );
    final payCount = (payments.first['c'] as num?)?.toInt() ?? 0;
    if (payCount > 0) {
      throw OilChangePostSaleException(
        'يوجد تحصيل دين لهذا العميل بعد الفاتورة — راجع الديون أولاً قبل التعديل أو الحذف.',
      );
    }
  }

  /// سطور الصرف المرتبطة بالبطاقة (الزيت، الهيدروليك، الفلاتر). سند لا يُقرأ
  /// يوقف الإلغاء بدل أن يُتجاوز بصمت.
  Future<
      List<
          (
            int,
            ({
              int productId,
              double liters,
              int warehouseId,
              double unitCostIqd,
            }),
          )>> _linkedStockLines(Map<String, dynamic> order) async {
    final ids = <int>[
      (order['stockVoucherId'] as num?)?.toInt() ?? 0,
      (order['hydraulicStockVoucherId'] as num?)?.toInt() ?? 0,
      (order['powerHydraulicStockVoucherId'] as num?)?.toInt() ?? 0,
      for (final line in oilFilterLinesDataFromRow(order))
        line.stockVoucherId ?? 0,
    ];
    final out = <(
      int,
      ({int productId, double liters, int warehouseId, double unitCostIqd}),
    )>[];
    for (final vid in ids) {
      if (vid <= 0) continue;
      final line =
          await OilChangeStockService.instance.readOutboundVoucherLine(vid);
      if (line == null) {
        AppLogger.warn('oil_post_sale', 'voucher #$vid unreadable');
        throw OilChangePostSaleException(
          'تعذّر قراءة صرف المخزون المرتبط بالبطاقة (سند #$vid)، فلم تُلغَ.',
        );
      }
      out.add((vid, line));
    }
    return out;
  }

  double _cashAmountForInvoice(Invoice invoice) {
    switch (invoice.type) {
      case InvoiceType.cash:
      case InvoiceType.delivery:
        return invoice.total;
      case InvoiceType.credit:
      case InvoiceType.installment:
        return invoice.advancePayment > 0 ? invoice.advancePayment : 0;
      case InvoiceType.debtCollection:
      case InvoiceType.installmentCollection:
        return invoice.total;
      case InvoiceType.supplierPayment:
      case InvoiceType.openingDebt:
        return 0;
    }
  }

  Future<String> _invoiceGlobalId(DatabaseExecutor txn, int invoiceId) async {
    final rows = await txn.query(
      'invoices',
      columns: ['global_id'],
      where: 'id = ?',
      whereArgs: [invoiceId],
      limit: 1,
    );
    if (rows.isEmpty) return const Uuid().v4();
    final g = (rows.first['global_id'] ?? '').toString().trim();
    return g.isEmpty ? const Uuid().v4() : g;
  }

  Future<void> _restoreInvoiceItemStock(
    DatabaseExecutor txn,
    List<InvoiceItem> items,
  ) async {
    for (final item in items) {
      final pvId = item.productVariantId;
      if (pvId != null && pvId > 0) {
        final q = item.baseQtyResolved.round();
        if (q > 0) {
          await txn.rawUpdate(
            'UPDATE product_variants SET quantity = quantity + ? '
            'WHERE id = ? AND deleted_at IS NULL',
            [q, pvId],
          );
        }
        continue;
      }
      final pid = item.productId;
      if (pid == null || pid <= 0) continue;
      await txn.rawUpdate(
        'UPDATE products SET qty = qty + ? WHERE id = ?',
        [item.baseQtyResolved, pid],
      );
    }
  }

  Future<void> _deductInvoiceItemStock(
    DatabaseExecutor txn,
    List<InvoiceItem> items,
  ) async {
    for (final item in items) {
      final pvId = item.productVariantId;
      if (pvId != null && pvId > 0) {
        final q = item.baseQtyResolved.round();
        if (q <= 0) continue;
        final affected = await txn.rawUpdate(
          'UPDATE product_variants SET quantity = quantity - ? '
          'WHERE id = ? AND deleted_at IS NULL AND quantity >= ?',
          [q, pvId, q],
        );
        if (affected < 1) {
          throw OilChangePostSaleException(
            'لا توجد كمية متوفرة لأحد بنود الفاتورة.',
          );
        }
        continue;
      }
      final pid = item.productId;
      if (pid == null || pid <= 0) continue;
      await txn.rawUpdate(
        'UPDATE products SET qty = qty - ? WHERE id = ?',
        [item.baseQtyResolved, pid],
      );
    }
  }

  Future<void> _insertInvoiceItems(
    DatabaseExecutor txn, {
    required int invoiceId,
    required String invoiceGlobalId,
    required String invoiceDateIso,
    required List<InvoiceItem> items,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    for (final item in items) {
      double stampedUnitCost = 0;
      final pid = item.productId;
      if (pid != null && pid > 0) {
        try {
          final wacRows = await txn.rawQuery(
            '''
            SELECT SUM(unitCost * qty) AS totalCost, SUM(qty) AS totalQty
            FROM product_batches
            WHERE productId = ? AND createdAt <= ?
            ''',
            [pid, invoiceDateIso],
          );
          if (wacRows.isNotEmpty) {
            final tc = (wacRows.first['totalCost'] as num?)?.toDouble() ?? 0;
            final tq = (wacRows.first['totalQty'] as num?)?.toDouble() ?? 0;
            if (tq > 0) stampedUnitCost = tc / tq;
          }
        } catch (_) {}
        if (stampedUnitCost <= 0) {
          final p = await txn.query(
            'products',
            columns: ['buyPrice'],
            where: 'id = ?',
            whereArgs: [pid],
            limit: 1,
          );
          if (p.isNotEmpty) {
            stampedUnitCost = (p.first['buyPrice'] as num?)?.toDouble() ?? 0;
          }
        }
      }

      String? productGlobalId;
      if (pid != null && pid > 0) {
        final rows = await txn.query(
          'products',
          columns: ['global_id'],
          where: 'id = ?',
          whereArgs: [pid],
          limit: 1,
        );
        if (rows.isNotEmpty) {
          final gid = (rows.first['global_id'] ?? '').toString().trim();
          if (gid.isNotEmpty) productGlobalId = gid;
        }
      }

      final base = item.baseQtyResolved;
      await txn.insert('invoice_items', {
        'global_id': const Uuid().v4(),
        'invoice_global_id': invoiceGlobalId,
        'product_global_id': productGlobalId,
        'updatedAt': nowIso,
        'invoiceId': invoiceId,
        'productName': item.productName,
        'quantity': base,
        'price': item.price,
        'priceFils': IqdMoney.toFils(item.price),
        'total': item.total,
        'totalFils': IqdMoney.toFils(item.total),
        'productId': item.productId,
        'unitCost': stampedUnitCost,
        'unitCostFils': IqdMoney.toFils(stampedUnitCost),
        'unitVariantId': item.unitVariantId,
        'unitLabel': item.unitLabel,
        'unitFactor': item.unitFactor <= 0 ? 1.0 : item.unitFactor,
        'enteredQty': item.enteredQtyResolved,
        'baseQty': base,
        'productVariantId': item.productVariantId,
        'variantColorNameSnapshot': item.variantColorNameSnapshot,
        'variantSizeSnapshot': item.variantSizeSnapshot,
      });
    }
  }

  Future<void> _syncCashLedgerForInvoice(
    DatabaseExecutor txn, {
    required int tenantId,
    required int invoiceId,
    required Invoice invoice,
    required double cashAmount,
    int? workShiftId,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rows = await txn.query(
      'cash_ledger',
      columns: ['id'],
      where: 'invoiceId = ? AND tenantId = ? AND deleted_at IS NULL',
      whereArgs: [invoiceId, tenantId],
      orderBy: 'id ASC',
    );

    final cashFils = IqdMoney.toFils(cashAmount);
    final cust = invoice.customerName.isEmpty ? 'عميل' : invoice.customerName;
    final typeLabel = invoice.type == InvoiceType.cash
        ? 'sale_cash'
        : (invoice.advancePayment > 0 ? 'sale_advance' : 'sale_cash');
    final desc = invoice.type == InvoiceType.cash
        ? 'بيع نقدي — $cust (فاتورة #$invoiceId)'
        : 'دفعة مقدمة — $cust (فاتورة #$invoiceId)';

    if (cashFils <= 0) {
      if (rows.isNotEmpty) {
        await txn.update(
          'cash_ledger',
          {'deleted_at': nowIso, 'updatedAt': nowIso},
          where: 'invoiceId = ? AND tenantId = ? AND deleted_at IS NULL',
          whereArgs: [invoiceId, tenantId],
        );
      }
      return;
    }

    if (rows.isEmpty) {
      await txn.insert('cash_ledger', {
        ...SyncSafety.newCashGlobalIdField(),
        'tenantId': tenantId,
        'transactionType': typeLabel,
        'amount': cashAmount,
        'amountFils': cashFils,
        'description': desc,
        'invoiceId': invoiceId,
        'workShiftId': workShiftId,
        'createdAt': DateTime.now().toIso8601String(),
        'updatedAt': nowIso,
      });
      return;
    }

    final keepId = rows.first['id'] as int;
    await txn.update(
      'cash_ledger',
      {
        'transactionType': typeLabel,
        'amount': cashAmount,
        'amountFils': cashFils,
        'description': desc,
        'updatedAt': nowIso,
      },
      where: 'id = ? AND tenantId = ? AND deleted_at IS NULL',
      whereArgs: [keepId, tenantId],
    );

    // أزل أي قيود مكررة لنفس الفاتورة.
    for (var i = 1; i < rows.length; i++) {
      final id = rows[i]['id'] as int?;
      if (id == null) continue;
      await txn.update(
        'cash_ledger',
        {'deleted_at': nowIso, 'updatedAt': nowIso},
        where: 'id = ? AND deleted_at IS NULL',
        whereArgs: [id],
      );
    }
  }
}
