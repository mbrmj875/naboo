part of 'database_helper.dart';

// ── الفواتير ──────────────────────────────────────────────────────────────

int? _tryParseLocalTenantId(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final asInt = int.tryParse(s);
  if (asInt != null && asInt > 0) return asInt;
  if (s.startsWith('local-')) {
    final tail = int.tryParse(s.substring(6));
    if (tail != null && tail > 0) return tail;
  }
  return null;
}

/// معرّف المستأجر المحلي الموحّد (SQLite) — يتجاهل `local-{userId}` من الجلسة.
Future<int> _resolveActiveTenantIdForLocalDb(DatabaseExecutor ex) async {
  try {
    final rows = await ex.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['_system.active_tenant_id'],
      limit: 1,
    );
    final fromSettings = rows.isEmpty
        ? null
        : int.tryParse((rows.first['value'] ?? '').toString());
    if (fromSettings != null && fromSettings > 0) return fromSettings;
  } catch (e, st) {
    AppLogger.error(
      'DBInvoices',
      'فشل قراءة active_tenant_id — fallback 1',
      e,
      st,
    );
  }
  // لا نستخدم local-{userId} من TenantContext كـ tenantId — يفصل ورديات الموظف عن لوحة المالك.
  return 1;
}

Future<int?> _resolveWorkShiftIdForInvoice(
  DatabaseExecutor txn, {
  required int tenantId,
  required Invoice invoice,
}) async {
  if (invoice.workShiftId != null && invoice.workShiftId! > 0) {
    return invoice.workShiftId;
  }
  return _resolveActorOpenShiftId(
    txn,
    tenantId: tenantId,
    actorName: invoice.createdByUserName,
  );
}

/// وردية المنفّذ المفتوحة: بمعرّف المستخدم، ثم باسمه، ثم أحدث وردية مفتوحة.
/// تُستعمل لكل قيد صندوق (فاتورة، عكس تحصيل، عكس دفعة مورد، قيد يدوي)
/// حتى لا يُسجَّل القيد على وردية موظف آخر.
Future<int?> _resolveActorOpenShiftId(
  DatabaseExecutor txn, {
  required int tenantId,
  String? actorName,
  int? actorUserId,
}) async {
  const openShift = '''
    deleted_at IS NULL
    AND (closedAt IS NULL OR TRIM(IFNULL(closedAt, '')) = '')
    AND (
      tenantId = ?
      OR NOT EXISTS (SELECT 1 FROM tenants t WHERE t.id = tenantId)
    )
  ''';
  final actor = (actorName ?? '').trim();
  var uid = (actorUserId != null && actorUserId > 0) ? actorUserId : null;
  if (uid == null && actor.isNotEmpty) {
    final userRows = await txn.rawQuery(
      '''
      SELECT id FROM users
      WHERE LOWER(TRIM(COALESCE(displayName, ''))) = LOWER(?)
         OR LOWER(TRIM(COALESCE(username, ''))) = LOWER(?)
      LIMIT 1
      ''',
      [actor, actor],
    );
    if (userRows.isNotEmpty) uid = userRows.first['id'] as int?;
  }
  if (uid != null) {
    final wsRows = await txn.rawQuery(
      '''
      SELECT id FROM work_shifts
      WHERE $openShift AND shiftStaffUserId = ?
      ORDER BY datetime(openedAt) DESC, id DESC
      LIMIT 1
      ''',
      [tenantId, uid],
    );
    if (wsRows.isNotEmpty) return wsRows.first['id'] as int?;
  }
  if (actor.isNotEmpty) {
    final byName = await txn.rawQuery(
      '''
      SELECT id FROM work_shifts
      WHERE $openShift
        AND LOWER(TRIM(COALESCE(shiftStaffName, ''))) = LOWER(?)
      ORDER BY datetime(openedAt) DESC, id DESC
      LIMIT 1
      ''',
      [tenantId, actor],
    );
    if (byName.isNotEmpty) return byName.first['id'] as int?;
  }
  final fallback = await txn.rawQuery(
    '''
    SELECT id FROM work_shifts
    WHERE $openShift
    ORDER BY datetime(openedAt) DESC, id DESC
    LIMIT 1
    ''',
    [tenantId],
  );
  if (fallback.isEmpty) return null;
  return fallback.first['id'] as int?;
}

Future<int?> _resolveActorUserIdForInvoice(
  DatabaseExecutor txn, {
  required Invoice invoice,
}) async {
  final actor = (invoice.createdByUserName ?? '').trim();
  if (actor.isEmpty) return null;
  final userRows = await txn.rawQuery(
    '''
    SELECT id FROM users
    WHERE LOWER(TRIM(COALESCE(displayName, ''))) = LOWER(?)
       OR LOWER(TRIM(COALESCE(username, ''))) = LOWER(?)
    LIMIT 1
    ''',
    [actor, actor],
  );
  if (userRows.isEmpty) return null;
  return userRows.first['id'] as int?;
}

Future<int?> _resolveShiftOwnerUserIdForInvoice(
  DatabaseExecutor txn, {
  required int? workShiftId,
}) async {
  if (workShiftId == null || workShiftId <= 0) return null;
  final rows = await txn.query(
    'work_shifts',
    columns: const ['shiftStaffUserId'],
    where: 'id = ?',
    whereArgs: [workShiftId],
    limit: 1,
  );
  if (rows.isEmpty) return null;
  final sid = (rows.first['shiftStaffUserId'] as num?)?.toInt();
  if (sid == null || sid <= 0) return null;
  return sid;
}

extension DbInvoices on DatabaseHelper {
  int _toFils(double amount) {
    if (!amount.isFinite || amount.isNaN) return 0;
    return (amount * 1000).round();
  }

  double _fromFils(int fils) => fils / 1000.0;

  /// قراءة مبلغ مالي مع أولوية أعمدة ...Fils وfallback للأعمدة القديمة.
  double _readMoneyWithFilsFallback(
    Map<String, dynamic> row, {
    required String filsKey,
    required String legacyKey,
  }) {
    final legacy = (row[legacyKey] as num?)?.toDouble() ?? 0.0;
    final rawFils = row[filsKey];
    final fils = rawFils is num ? rawFils.toInt() : int.tryParse('$rawFils');
    if (fils == null) return legacy;
    if (fils == 0 && legacy.abs() > 1e-9) return legacy;
    return _fromFils(fils);
  }

  /// استعلام صفحات للفواتير **بدون** بنودها (items) لتفادي تحميل ضخم للذاكرة.
  ///
  /// - [tabIndex] يطابق تبويبات شاشة الفواتير: 0 الكل، 1 مدفوعة، 2 غير مدفوعة،
  ///   3 مرتجع، 4 تقسيط.
  /// - [sort] يدعم: date_desc | date_asc | amount_desc | amount_asc
  /// - [query] يبحث في: اسم العميل، رقم الفاتورة، هاتف العميل (إن وجد).
  Future<List<Invoice>> queryInvoicesPage({
    required int tabIndex,
    required String sort,
    required String query,
    required int limit,
    required int offset,
  }) async {
    final db = await database;
    final q = query.trim();
    final qLower = q.toLowerCase();
    final qDigits = q.replaceAll(RegExp(r'\D'), '');

    final where = <String>[];
    final args = <Object?>[];

    // تبويب
    switch (tabIndex) {
      case 1:
        // مدفوعة: نقدي + تحصيل دين/قسط + ليست مرتجعة
        where.add('i.isReturned = 0');
        where.add('i.type IN (?,?,?)');
        args.addAll([
          InvoiceType.cash.index,
          InvoiceType.debtCollection.index,
          InvoiceType.installmentCollection.index,
        ]);
        break;
      case 2:
        // غير مدفوعة: آجل + ليست مرتجعة
        where.add('i.isReturned = 0');
        where.add('i.type IN (?, ?)');
        args.addAll([InvoiceType.credit.index, InvoiceType.openingDebt.index]);
        break;
      case 3:
        where.add('i.isReturned = 1');
        break;
      case 4:
        where.add('i.isReturned = 0');
        where.add('i.type = ?');
        args.add(InvoiceType.installment.index);
        break;
      default:
        break;
    }

    // بحث
    if (qLower.isNotEmpty) {
      final or = <String>[
        'LOWER(i.customerName) LIKE ?',
        "CAST(i.id AS TEXT) LIKE ?",
      ];
      args.addAll(['%$qLower%', '%$qLower%']);
      if (qDigits.length >= 2) {
        // phone قد يحتوي رموز/مسافات؛ هذا LIKE بسيط لكنه عملي.
        or.add('c.phone LIKE ?');
        args.add('%$qDigits%');
      }
      where.add('(${or.join(' OR ')})');
    }

    final orderBy = switch (sort) {
      'date_asc' => 'i.date ASC',
      'amount_desc' => 'i.total DESC',
      'amount_asc' => 'i.total ASC',
      _ => 'i.date DESC',
    };

    final whereSql = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final rows = await db.rawQuery(
      '''
      SELECT
        i.*,
        c.phone AS customerPhone
      FROM invoices i
      LEFT JOIN customers c ON c.id = i.customerId
      $whereSql
      ORDER BY $orderBy
      LIMIT ? OFFSET ?
    ''',
      [...args, limit, offset],
    );

    return rows.whereType<Map<String, dynamic>>().map((invoiceMap) {
      return Invoice(
        id: invoiceMap['id'] as int?,
        customerName: invoiceMap['customerName'] as String? ?? '',
        date:
            DateTime.tryParse((invoiceMap['date'] ?? '').toString()) ??
            DateTime.fromMillisecondsSinceEpoch(0),
        type: invoiceTypeFromDb(invoiceMap['type']),
        items: const <InvoiceItem>[],
        discount: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'discountFils',
          legacyKey: 'discount',
        ),
        tax: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'taxFils',
          legacyKey: 'tax',
        ),
        advancePayment: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'advancePaymentFils',
          legacyKey: 'advancePayment',
        ),
        total: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'totalFils',
          legacyKey: 'total',
        ),
        isReturned: invoiceMap['isReturned'] == 1,
        originalInvoiceId: invoiceMap['originalInvoiceId'] as int?,
        deliveryAddress: invoiceMap['deliveryAddress'] as String?,
        createdByUserName: invoiceMap['createdByUserName'] as String?,
        discountPercent:
            (invoiceMap['discountPercent'] as num?)?.toDouble() ?? 0,
        workShiftId: invoiceMap['workShiftId'] as int?,
        customerId: invoiceMap['customerId'] as int?,
        loyaltyDiscount:
            (invoiceMap['loyaltyDiscount'] as num?)?.toDouble() ?? 0,
        loyaltyPointsRedeemed:
            (invoiceMap['loyaltyPointsRedeemed'] as num?)?.toInt() ?? 0,
        loyaltyPointsEarned:
            (invoiceMap['loyaltyPointsEarned'] as num?)?.toInt() ?? 0,
        installmentInterestPct:
            (invoiceMap['installmentInterestPct'] as num?)?.toDouble() ?? 0,
        installmentPlannedMonths:
            (invoiceMap['installmentPlannedMonths'] as num?)?.toInt() ?? 0,
        installmentFinancedAmount:
            (invoiceMap['installmentFinancedAmount'] as num?)?.toDouble() ?? 0,
        installmentInterestAmount:
            (invoiceMap['installmentInterestAmount'] as num?)?.toDouble() ?? 0,
        installmentTotalWithInterest:
            (invoiceMap['installmentTotalWithInterest'] as num?)?.toDouble() ??
            0,
        installmentSuggestedMonthly:
            (invoiceMap['installmentSuggestedMonthly'] as num?)?.toDouble() ??
            0,
      );
    }).toList();
  }

  Future<int> countInvoicesForPageQuery({
    required int tabIndex,
    required String query,
  }) async {
    final db = await database;
    final q = query.trim();
    final qLower = q.toLowerCase();
    final qDigits = q.replaceAll(RegExp(r'\D'), '');

    final where = <String>[];
    final args = <Object?>[];

    switch (tabIndex) {
      case 1:
        where.add('i.isReturned = 0');
        where.add('i.type IN (?,?,?)');
        args.addAll([
          InvoiceType.cash.index,
          InvoiceType.debtCollection.index,
          InvoiceType.installmentCollection.index,
        ]);
        break;
      case 2:
        where.add('i.isReturned = 0');
        where.add('i.type IN (?, ?)');
        args.addAll([InvoiceType.credit.index, InvoiceType.openingDebt.index]);
        break;
      case 3:
        where.add('i.isReturned = 1');
        break;
      case 4:
        where.add('i.isReturned = 0');
        where.add('i.type = ?');
        args.add(InvoiceType.installment.index);
        break;
      default:
        break;
    }

    if (qLower.isNotEmpty) {
      final or = <String>[
        'LOWER(i.customerName) LIKE ?',
        "CAST(i.id AS TEXT) LIKE ?",
      ];
      args.addAll(['%$qLower%', '%$qLower%']);
      if (qDigits.length >= 2) {
        or.add('c.phone LIKE ?');
        args.add('%$qDigits%');
      }
      where.add('(${or.join(' OR ')})');
    }

    final whereSql = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final rows = await db.rawQuery('''
      SELECT COUNT(*) AS c
      FROM invoices i
      LEFT JOIN customers c ON c.id = i.customerId
      $whereSql
    ''', args);
    if (rows.isEmpty) return 0;
    final n = (rows.first['c'] as num?)?.toInt() ?? 0;
    return n;
  }

  /// إدراج فاتورة داخل معاملة مفتوحة (بيع، أو سند قبض دين/قسط).
  /// كل فاتورة تكتب حركات مخزونها بنوعها («بيع»، «إرجاع»، «بيع مباشر»)
  /// واسم الموظف ورقم الفاتورة، فتظهر بأسمائها في «حركات المخزون».
  Future<int> _insertInvoiceInTransaction(
    Transaction txn,
    Invoice invoice,
    LoyaltySettingsData loyaltySettings, {
    required bool enforceStockNonZero,
    bool syncWarehouseStock = false,
  }) async {
    final actor = (invoice.createdByUserName ?? '').trim();
    final before = await StockLedgerRefs.lastRowId(txn);
    final id = await StockEngine.withContext(
      txn,
      StockMoveContext(
        kind: invoice.isReturned
            ? StockMoveKind.saleReturn
            : (syncWarehouseStock
                ? StockMoveKind.directSale
                : StockMoveKind.sale),
        actor: actor.isEmpty ? null : actor,
      ),
      () => _insertInvoiceInTransactionBody(
        txn,
        invoice,
        loyaltySettings,
        enforceStockNonZero: enforceStockNonZero,
        syncWarehouseStock: syncWarehouseStock,
      ),
    );
    await StockLedgerRefs.stampSince(txn, before, 'invoice:$id');
    return id;
  }

  Future<int> _insertInvoiceInTransactionBody(
    Transaction txn,
    Invoice invoice,
    LoyaltySettingsData loyaltySettings, {
    required bool enforceStockNonZero,
    bool syncWarehouseStock = false,
  }) async {
    _validateInvoiceForSave(invoice);
    final tenantId = await _resolveActiveTenantIdForLocalDb(txn);
    final actor = (invoice.createdByUserName ?? '').trim();
    final actorLabel = actor.isEmpty ? 'غير معروف' : actor;
    final serviceReceipt =
        invoice.type == InvoiceType.debtCollection ||
        invoice.type == InvoiceType.installmentCollection ||
        invoice.type == InvoiceType.supplierPayment;

    final loyaltyActive =
        loyaltySettings.enabled &&
        invoice.customerId != null &&
        !invoice.isReturned &&
        !serviceReceipt;
    final loyaltyDiscount = loyaltyActive ? invoice.loyaltyDiscount : 0.0;
    final loyaltyRedeem = loyaltyActive ? invoice.loyaltyPointsRedeemed : 0;

    final shiftId = await _resolveWorkShiftIdForInvoice(
      txn,
      tenantId: tenantId,
      invoice: invoice,
    );
    final actorUserId = await _resolveActorUserIdForInvoice(
      txn,
      invoice: invoice,
    );
    final shiftOwnerUserId = await _resolveShiftOwnerUserIdForInvoice(
      txn,
      workShiftId: shiftId,
    );
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final preset = invoice.presetGlobalId?.trim().toLowerCase() ?? '';
    final invoiceGlobalId = preset.isNotEmpty ? preset : const Uuid().v4();

    final id = await txn.insert('invoices', {
      'tenantId': tenantId,
      'global_id': invoiceGlobalId,
      'customerName': invoice.customerName,
      'date': invoice.date.toIso8601String(),
      'type': invoice.type.index,
      'discount': invoice.discount,
      'discountFils': _toFils(invoice.discount),
      'tax': invoice.tax,
      'taxFils': _toFils(invoice.tax),
      'advancePayment': invoice.advancePayment,
      'advancePaymentFils': _toFils(invoice.advancePayment),
      'total': invoice.total,
      'totalFils': _toFils(invoice.total),
      'isReturned': invoice.isReturned ? 1 : 0,
      'originalInvoiceId': invoice.originalInvoiceId,
      'deliveryAddress': invoice.deliveryAddress,
      'createdByUserName': invoice.createdByUserName,
      'actorUserId': actorUserId,
      'shiftOwnerUserId': shiftOwnerUserId,
      'discountPercent': invoice.discountPercent,
      'workShiftId': shiftId,
      'customerId': invoice.customerId,
      'loyaltyDiscount': loyaltyDiscount,
      'loyaltyDiscountFils': _toFils(loyaltyDiscount),
      'loyaltyPointsRedeemed': loyaltyRedeem,
      'loyaltyPointsEarned': 0,
      'installmentInterestPct': invoice.installmentInterestPct,
      'installmentPlannedMonths': invoice.installmentPlannedMonths,
      'installmentFinancedAmount': invoice.installmentFinancedAmount,
      'installmentInterestAmount': invoice.installmentInterestAmount,
      'installmentTotalWithInterest': invoice.installmentTotalWithInterest,
      'installmentSuggestedMonthly': invoice.installmentSuggestedMonthly,
      'updatedAt': nowIso,
      if (invoice.originalInvoiceGlobalId != null)
        'originalInvoiceGlobalId': invoice.originalInvoiceGlobalId,
      if (invoice.returnReason != null) 'returnReason': invoice.returnReason,
      if (invoice.returnMeta != null) 'returnMeta': invoice.returnMeta,
    });
    await _insertActivityLogInTxn(
      txn,
      type: invoice.isReturned ? 'invoice_returned' : 'invoice_created',
      refTable: 'invoices',
      refId: id,
      title: invoice.isReturned ? 'تسجيل مرتجع فاتورة' : 'تسجيل فاتورة',
      details:
          'المنفّذ: $actorLabel — العميل: ${invoice.customerName.isEmpty ? 'عميل' : invoice.customerName} — النوع: ${invoice.type.name}',
      amount: invoice.isReturned ? -invoice.total : invoice.total,
    );

    for (final item in invoice.items) {
      // تثبيت تكلفة الشراء لحظة البيع: المتوسط المرجّح في buyPrice (ق-9).
      // product_batches لا يكتبه أي مسار (ع-7)، فلا يُقرأ.
      double stampedUnitCost = 0.0;
      if (item.productId != null) {
        if (stampedUnitCost <= 0) {
          try {
            final p = await txn.query(
              'products',
              columns: ['buyPrice'],
              where: 'id = ?',
              whereArgs: [item.productId],
              limit: 1,
            );
            if (p.isNotEmpty) {
              stampedUnitCost =
                  (p.first['buyPrice'] as num?)?.toDouble() ?? 0.0;
            }
          } catch (e) {
            AppLogger.warn(
              'DbInvoices',
              'buyPrice fallback failed for product ${item.productId}: $e',
            );
          }
        }
      }
      String? productGlobalId;
      final pid = item.productId;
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
        'invoiceId': id,
        'productName': item.productName,
        'quantity': base,
        'price': item.price,
        'priceFils': _toFils(item.price),
        'total': item.total,
        'totalFils': _toFils(item.total),
        'productId': item.productId,
        'unitCost': stampedUnitCost,
        'unitCostFils': _toFils(stampedUnitCost),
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

    if (!invoice.isReturned) {
      final warehouseLines =
          <({int productId, double qty, double unitPrice})>[];
      if (!serviceReceipt) {
        // و1: البيع بلا رصيد ممنوع افتراضياً في كل مسارات الفاتورة.
        // الملابس (المقاسات) لها فحصها الخاص أدناه.
        await ProductUnits.enforceWholePieces(txn, [
          for (final item in invoice.items)
            if (item.productId != null && item.productVariantId == null)
              (item.productId!, item.baseQtyResolved, item.productName),
        ]);
        await NegativeStockPolicy.enforce(txn, [
          for (final item in invoice.items)
            if (item.productId != null && item.productVariantId == null)
              StockNeed(item.productId!, item.baseQtyResolved),
        ]);
        if (enforceStockNonZero) {
          // منع البيع عند مخزون 0 في الوضع المقيّد (طبقة الخدمة).
          for (final item in invoice.items) {
            final pid = item.productId;
            if (pid == null) continue;
            final rows = await txn.query(
              'products',
              columns: ['qty'],
              where: 'id = ?',
              whereArgs: [pid],
              limit: 1,
            );
            if (rows.isEmpty) continue;
            final q = (rows.first['qty'] as num?)?.toDouble() ?? 0.0;
            if (q <= 1e-12 && item.baseQtyResolved > 1e-12) {
              throw FormatException(
                'لا يمكن بيع «${item.productName}» لأن المخزون صفر في الوضع المقيّد.',
              );
            }
          }
        }
        for (final item in invoice.items) {
          final pvId = item.productVariantId;
          if (pvId != null) {
            // الملابس: لا نسمح بالبيع بالسالب حتى لو كان المنتج يسمح بالسالب.
            final allowNeg = false;
            final delta = item.baseQtyResolved;
            final q = delta.round();
            if ((delta - q).abs() > 1e-9) {
              throw const FormatException(
                'كمية الملابس يجب أن تكون رقماً صحيحاً.',
              );
            }
            final affected = await txn.rawUpdate(
              'UPDATE product_variants SET quantity = quantity - ? '
              'WHERE id = ? AND deleted_at IS NULL AND quantity >= ?',
              [q, pvId, q],
            );
            if (affected < 1 && !allowNeg) {
              throw const FormatException(
                'لا توجد كمية متوفرة لهذا المقاس/اللون.',
              );
            }

            // Sync mutation for this variant (best-effort).
            try {
              final vRows = await txn.query(
                'product_variants',
                columns: [
                  'global_id',
                  'productId',
                  'colorId',
                  'size',
                  'quantity',
                  'barcode',
                  'sku',
                ],
                where: 'id = ?',
                whereArgs: [pvId],
                limit: 1,
              );
              if (vRows.isNotEmpty) {
                final v = vRows.first;
                final vGlobal = (v['global_id'] ?? '').toString().trim();
                final productId = (v['productId'] as num?)?.toInt() ?? 0;
                final colorId = (v['colorId'] as num?)?.toInt() ?? 0;
                if (vGlobal.isNotEmpty && productId > 0 && colorId > 0) {
                  final pRows = await txn.query(
                    'products',
                    columns: ['global_id'],
                    where: 'id = ?',
                    whereArgs: [productId],
                    limit: 1,
                  );
                  final cRows = await txn.query(
                    'product_colors',
                    columns: ['global_id'],
                    where: 'id = ?',
                    whereArgs: [colorId],
                    limit: 1,
                  );
                  final pGlobal = pRows.isEmpty
                      ? ''
                      : (pRows.first['global_id'] ?? '').toString().trim();
                  final cGlobal = cRows.isEmpty
                      ? ''
                      : (cRows.first['global_id'] ?? '').toString().trim();
                  if (pGlobal.isNotEmpty && cGlobal.isNotEmpty) {
                    final nowIso = DateTime.now().toUtc().toIso8601String();
                    await SyncQueueService.instance.enqueueMutation(
                      txn,
                      entityType: 'product_variant',
                      globalId: vGlobal,
                      operation: 'UPDATE',
                      payload: {
                        'id': vGlobal,
                        'product_id': pGlobal,
                        'color_id': cGlobal,
                        'size': (v['size'] ?? '').toString(),
                        'quantity': (v['quantity'] as num?)?.toInt() ?? 0,
                        'barcode': (v['barcode'] ?? '').toString(),
                        'sku': (v['sku'] ?? '').toString(),
                        'updated_at': nowIso,
                      },
                    );
                  }
                }
              }
            } catch (e, st) {
              AppLogger.error(
                'DBInvoices',
                'فشل طابور مزامنة متغير ملابس',
                e,
                st,
              );
            }

            continue;
          }
          final pid = item.productId;
          if (pid == null) continue;
          await txn.rawUpdate(
            'UPDATE products SET qty = qty - ? WHERE id = ?',
            [item.baseQtyResolved, pid],
          );
          if (syncWarehouseStock) {
            final tracked = await txn.query(
              'products',
              columns: ['trackInventory'],
              where: 'id = ? AND tenantId = ?',
              whereArgs: [pid, tenantId],
              limit: 1,
            );
            final tracks =
                tracked.isNotEmpty &&
                ((tracked.first['trackInventory'] as num?)?.toInt() ?? 1) != 0;
            if (tracks) {
              warehouseLines.add((
                productId: pid,
                qty: item.baseQtyResolved,
                unitPrice: item.price,
              ));
            }
          }
        }
        if (syncWarehouseStock && warehouseLines.isNotEmpty) {
          await _syncDirectSaleWarehouseOut(
            txn,
            tenantId: tenantId,
            invoiceId: id,
            lines: warehouseLines,
          );
        }
      }

      if (invoice.type == InvoiceType.supplierPayment) {
        if (invoice.supplierPaymentAffectsCash && _toFils(invoice.total) > 0) {
          final cust = invoice.customerName.isEmpty
              ? 'مورد'
              : invoice.customerName;
          await txn.insert('cash_ledger', {
            ...SyncSafety.newCashGlobalIdField(),
            'tenantId': tenantId,
            'transactionType': 'supplier_payment',
            'amount': -invoice.total,
            'amountFils': _toFils(-invoice.total),
            'description': 'دفع مورد — $cust (سند #${id.toString()})',
            'invoiceId': id,
            'workShiftId': shiftId,
            'actorUserId': actorUserId,
            'shiftOwnerUserId': shiftOwnerUserId,
            'createdAt': DateTime.now().toIso8601String(),
          });
          await _insertActivityLogInTxn(
            txn,
            type: 'cash_entry_created',
            refTable: 'cash_ledger',
            refId: id,
            title: 'قيد صندوق: دفع مورد',
            details: 'المنفّذ: $actorLabel — الفاتورة #$id — $cust',
            amount: -invoice.total,
          );
        }
      } else {
        final cashAmount = _cashAmountForInvoice(invoice);
        if (cashAmount > 0) {
          final String typeLabel;
          if (invoice.type == InvoiceType.cash) {
            typeLabel = 'sale_cash';
          } else if (invoice.type == InvoiceType.debtCollection) {
            typeLabel = 'debt_collection';
          } else if (invoice.type == InvoiceType.installmentCollection) {
            typeLabel = 'installment_collection';
          } else {
            typeLabel = invoice.advancePayment > 0
                ? 'sale_advance'
                : 'sale_other';
          }
          final cust = invoice.customerName.isEmpty
              ? 'عميل'
              : invoice.customerName;
          final desc = serviceReceipt
              ? (invoice.type == InvoiceType.debtCollection
                    ? 'سند تحصيل دين #$id — $cust'
                    : 'سند تسديد قسط #$id — $cust')
              : 'فاتورة بيع #${id.toString()} — $cust';
          await txn.insert('cash_ledger', {
            ...SyncSafety.newCashGlobalIdField(),
            'tenantId': tenantId,
            'transactionType': typeLabel,
            'amount': cashAmount,
            'amountFils': _toFils(cashAmount),
            'description': desc,
            'invoiceId': id,
            'workShiftId': shiftId,
            'actorUserId': actorUserId,
            'shiftOwnerUserId': shiftOwnerUserId,
            'createdAt': DateTime.now().toIso8601String(),
          });
          await _insertActivityLogInTxn(
            txn,
            type: 'cash_entry_created',
            refTable: 'cash_ledger',
            refId: id,
            title: 'قيد صندوق مرتبط بفاتورة',
            details:
                'المنفّذ: $actorLabel — الفاتورة #$id — نوع القيد: $typeLabel',
            amount: cashAmount,
          );
        }
      }
    } else {
      if (!serviceReceipt) {
        for (final item in invoice.items) {
          final pvId = item.productVariantId;
          if (pvId != null) {
            // الملابس: إعادة الكمية إلى product_variants (مرآة مسار البيع).
            final delta = item.baseQtyResolved;
            final q = delta.round();
            if ((delta - q).abs() > 1e-9) {
              throw const FormatException(
                'كمية الملابس يجب أن تكون رقماً صحيحاً.',
              );
            }
            await txn.rawUpdate(
              'UPDATE product_variants SET quantity = quantity + ? '
              'WHERE id = ? AND deleted_at IS NULL',
              [q, pvId],
            );

            // Sync mutation for this variant (best-effort).
            try {
              final vRows = await txn.query(
                'product_variants',
                columns: [
                  'global_id',
                  'productId',
                  'colorId',
                  'size',
                  'quantity',
                  'barcode',
                  'sku',
                ],
                where: 'id = ?',
                whereArgs: [pvId],
                limit: 1,
              );
              if (vRows.isNotEmpty) {
                final v = vRows.first;
                final vGlobal = (v['global_id'] ?? '').toString().trim();
                final productId = (v['productId'] as num?)?.toInt() ?? 0;
                final colorId = (v['colorId'] as num?)?.toInt() ?? 0;
                if (vGlobal.isNotEmpty && productId > 0 && colorId > 0) {
                  final pRows = await txn.query(
                    'products',
                    columns: ['global_id'],
                    where: 'id = ?',
                    whereArgs: [productId],
                    limit: 1,
                  );
                  final cRows = await txn.query(
                    'product_colors',
                    columns: ['global_id'],
                    where: 'id = ?',
                    whereArgs: [colorId],
                    limit: 1,
                  );
                  final pGlobal = pRows.isEmpty
                      ? ''
                      : (pRows.first['global_id'] ?? '').toString().trim();
                  final cGlobal = cRows.isEmpty
                      ? ''
                      : (cRows.first['global_id'] ?? '').toString().trim();
                  if (pGlobal.isNotEmpty && cGlobal.isNotEmpty) {
                    final nowIso = DateTime.now().toUtc().toIso8601String();
                    await SyncQueueService.instance.enqueueMutation(
                      txn,
                      entityType: 'product_variant',
                      globalId: vGlobal,
                      operation: 'UPDATE',
                      payload: {
                        'id': vGlobal,
                        'product_id': pGlobal,
                        'color_id': cGlobal,
                        'size': (v['size'] ?? '').toString(),
                        'quantity': (v['quantity'] as num?)?.toInt() ?? 0,
                        'barcode': (v['barcode'] ?? '').toString(),
                        'sku': (v['sku'] ?? '').toString(),
                        'updated_at': nowIso,
                      },
                    );
                  }
                }
              }
            } catch (e, st) {
              AppLogger.error(
                'DBInvoices',
                'فشل طابور مزامنة متغير ملابس (مرتجع)',
                e,
                st,
              );
            }
            continue;
          }
          final pid = item.productId;
          if (pid == null) continue;
          await txn.rawUpdate(
            'UPDATE products SET qty = qty + ? WHERE id = ?',
            [item.baseQtyResolved, pid],
          );
        }
      }
      final refund = _cashAmountForInvoice(invoice);
      if (refund > 0) {
        await txn.insert('cash_ledger', {
            ...SyncSafety.newCashGlobalIdField(),
          'tenantId': tenantId,
          'transactionType': 'sale_return',
          'amount': -refund,
          'amountFils': _toFils(-refund),
          'description':
              'مرتجع فاتورة #${id.toString()}${invoice.originalInvoiceId != null ? ' (أصل #${invoice.originalInvoiceId})' : ''} — ${invoice.customerName.isEmpty ? 'عميل' : invoice.customerName}',
          'invoiceId': id,
          'workShiftId': shiftId,
          'actorUserId': actorUserId,
          'shiftOwnerUserId': shiftOwnerUserId,
          'createdAt': DateTime.now().toIso8601String(),
        });
        await _insertActivityLogInTxn(
          txn,
          type: 'cash_entry_created',
          refTable: 'cash_ledger',
          refId: id,
          title: 'قيد صندوق: مرتجع بيع',
          details: 'المنفّذ: $actorLabel — الفاتورة #$id',
          amount: -refund,
        );
      }
      // مرتجع آجل: يُخصم من دين الفاتورة الأصلية داخل نفس المعاملة، فلا يبقى
      // مرتجع محفوظ بلا خصم من الدين إن فشلت خطوة لاحقة.
      final origId = invoice.originalInvoiceId;
      if (invoice.type == InvoiceType.credit && origId != null && origId > 0) {
        await _applyReturnToCreditInvoiceDebtInTxn(
          txn,
          tenantId: tenantId,
          originalInvoiceId: origId,
          amountFils: _toFils(invoice.total),
        );
      }
    }

    if (loyaltyActive) {
      await _applyLoyaltyForNewInvoice(
        txn,
        invoiceId: id,
        invoice: invoice,
        effectiveLoyaltyDiscount: loyaltyDiscount,
        effectiveLoyaltyRedeem: loyaltyRedeem,
        settings: loyaltySettings,
      );
    }

    return id;
  }

  /// يخصم كمية البيع المباشر من رصيد المستودع حتى لو تجاوزت المتاح،
  /// ويسجّل السند بالرصيد قبل وبعد حتى يطابق رقم المنتج.
  Future<void> _syncDirectSaleWarehouseOut(
    Transaction txn, {
    required int tenantId,
    required int invoiceId,
    required List<({int productId, double qty, double unitPrice})> lines,
  }) async {
    final warehouses = await txn.query(
      'warehouses',
      columns: ['id'],
      where: 'tenantId = ? AND isActive = 1',
      whereArgs: [tenantId],
      orderBy: 'isDefault DESC, id ASC',
      limit: 1,
    );
    if (warehouses.isEmpty) return;
    final fallbackWarehouseId = (warehouses.first['id'] as num).toInt();
    final nowIso = DateTime.now().toIso8601String();
    final voucherId = await txn.insert('stock_vouchers', {
      'tenantId': tenantId,
      'voucherNo': 'DS-$invoiceId',
      'voucherType': 'out',
      'voucherDate': nowIso,
      'warehouseFromId': fallbackWarehouseId,
      'warehouseToId': null,
      'notes': 'بيع مباشر #$invoiceId',
      'sourceType': 'oil_direct_sale',
      'sourceName': 'بيع مباشر',
      'sourceRefId': invoiceId,
      'createdAt': nowIso,
    });

    // الرصيد خُصم من «المحل» قبل هذا، و`product_warehouse_stock` مرآة له.
    // السند هنا وثيقة فقط بالرصيد قبل وبعد.
    for (final line in lines) {
      if (line.qty <= 1e-12) continue;
      final bookRows = await txn.query(
        'products',
        columns: ['qty'],
        where: 'id = ?',
        whereArgs: [line.productId],
        limit: 1,
      );
      final book = bookRows.isEmpty
          ? -line.qty
          : (bookRows.first['qty'] as num?)?.toDouble() ?? -line.qty;
      await txn.insert('stock_voucher_items', {
        'tenantId': tenantId,
        'voucherId': voucherId,
        'productId': line.productId,
        'qty': line.qty,
        'unitPrice': line.unitPrice,
        'total': line.qty * line.unitPrice,
        'stockBefore': book + line.qty,
        'stockAfter': book,
        'baseQty': line.qty,
      });
    }
  }

  Future<int> insertInvoiceWithPolicy(
    Invoice invoice, {
    required bool enforceStockNonZero,
    bool syncWarehouseStock = false,
  }) async {
    _validateInvoiceForSave(invoice);
    final db = await database;
    final loyaltySettings = await _readLoyaltySettings(db);
    final id = await db.transaction<int>(
      (txn) => _insertInvoiceInTransaction(
        txn,
        invoice,
        loyaltySettings,
        enforceStockNonZero: enforceStockNonZero,
        syncWarehouseStock: syncWarehouseStock,
      ),
    );
    CloudSyncService.instance.scheduleSyncSoon();
    // ق-6: البيع المباشر بلا رصيد يمر، ويصل للمالك تنبيه «رصيد سالب».
    // البيع العادي ينبّه من شاشته (add_invoice_screen).
    if (syncWarehouseStock && !invoice.isReturned) {
      unawaited(_notifyNegativeAfterSale(db, invoice, id));
    }
    return id;
  }

  Future<void> _notifyNegativeAfterSale(
    Database db,
    Invoice invoice,
    int invoiceId,
  ) async {
    try {
      final ids = {
        for (final i in invoice.items)
          if ((i.productId ?? 0) > 0) i.productId!,
      };
      if (ids.isEmpty) return;
      final rows = await db.rawQuery(
        'SELECT id, name, qty FROM products WHERE trackInventory = 1 '
        'AND qty < 0 AND id IN (${List.filled(ids.length, '?').join(',')})',
        ids.toList(),
      );
      if (rows.isEmpty) return;
      await NegativeStockAlerts.notify(
        source: 'direct_sale',
        ref: '$invoiceId',
        staffName: (invoice.createdByUserName ?? '').trim(),
        lines: [
          for (final r in rows)
            (
              productId: (r['id'] as num).toInt(),
              name: (r['name'] ?? '').toString(),
              after: (r['qty'] as num?)?.toDouble() ?? 0,
            ),
        ],
      );
    } catch (e) {
      AppLogger.warn('DbInvoices', 'negative stock notice skipped: $e');
    }
  }

  void _validateInvoiceForSave(Invoice invoice) {
    const moneyTol = 0.05;
    const moneyTolFils = 50;

    bool isFiniteNum(double v) => v.isFinite && !v.isNaN;

    void ensureFinite(String label, double v) {
      if (!isFiniteNum(v)) {
        throw const FormatException(
          'بيانات الفاتورة غير صالحة (قيمة رقمية غير منتهية).',
        );
      }
      if (_toFils(v) < -moneyTolFils) {
        throw FormatException('لا يمكن أن يكون $label أقل من الصفر.');
      }
    }

    if (invoice.items.isEmpty) {
      throw const FormatException('لا يمكن حفظ فاتورة بدون بنود.');
    }

    ensureFinite('الخصم', invoice.discount);
    ensureFinite('الضريبة', invoice.tax);
    ensureFinite('الدفعة المقدمة', invoice.advancePayment);
    ensureFinite('إجمالي الفاتورة', invoice.total);

    if (!isFiniteNum(invoice.discountPercent) ||
        invoice.discountPercent < -moneyTol ||
        invoice.discountPercent > 100 + moneyTol) {
      throw const FormatException('نسبة الخصم يجب أن تكون بين 0% و100%.');
    }

    final serviceReceipt =
        invoice.type == InvoiceType.debtCollection ||
        invoice.type == InvoiceType.installmentCollection ||
        invoice.type == InvoiceType.supplierPayment;
    if (serviceReceipt && invoice.items.length != 1) {
      throw const FormatException(
        'سندات التحصيل/الدفع يجب أن تحتوي على بند واحد فقط.',
      );
    }

    final requiresCustomerLink =
        invoice.type == InvoiceType.credit ||
        invoice.type == InvoiceType.installment;
    if (requiresCustomerLink) {
      final customerId = invoice.customerId;
      if (customerId == null || customerId <= 0) {
        throw const FormatException(
          'لا يمكن حفظ فاتورة دين/تقسيط بدون ربط العميل ببطاقته (customerId).',
        );
      }
    }

    var subtotal = 0.0;
    for (var i = 0; i < invoice.items.length; i++) {
      final item = invoice.items[i];
      final lineNo = i + 1;
      final enteredQty = item.enteredQtyResolved;
      final baseQty = item.baseQtyResolved;

      if (item.productName.trim().isEmpty) {
        throw FormatException('اسم المنتج في البند رقم $lineNo مطلوب.');
      }
      ensureFinite('سعر البند رقم $lineNo', item.price);
      ensureFinite('إجمالي البند رقم $lineNo', item.total);
      if (!isFiniteNum(enteredQty) || enteredQty <= 0) {
        throw FormatException(
          'كمية البيع في البند رقم $lineNo يجب أن تكون أكبر من صفر.',
        );
      }
      if (!isFiniteNum(baseQty) || baseQty <= 0) {
        throw FormatException(
          'كمية المخزون الأساسية في البند رقم $lineNo غير صالحة.',
        );
      }
      if (item.productId != null && item.productId! <= 0) {
        throw FormatException('معرّف المنتج في البند رقم $lineNo غير صالح.');
      }

      final expectedLineFils = _toFils(item.price * enteredQty);
      final itemTotalFils = _toFils(item.total);
      if ((expectedLineFils - itemTotalFils).abs() > moneyTolFils) {
        throw FormatException(
          'إجمالي البند رقم $lineNo غير متطابق مع السعر × الكمية.',
        );
      }

      subtotal += item.total;
    }

    final subtotalFils = _toFils(subtotal);
    final discountFils = _toFils(invoice.discount);
    final taxFils = _toFils(invoice.tax);
    final totalFils = _toFils(invoice.total);
    final advanceFils = _toFils(invoice.advancePayment);

    if (discountFils - subtotalFils > moneyTolFils) {
      throw const FormatException('قيمة الخصم لا يمكن أن تتجاوز مجموع البنود.');
    }

    final expectedTotalFils = subtotalFils - discountFils + taxFils;
    if ((expectedTotalFils - totalFils).abs() > moneyTolFils) {
      throw const FormatException(
        'إجمالي الفاتورة غير متطابق مع مجموع البنود بعد الخصم والضريبة.',
      );
    }
    if (advanceFils - totalFils > moneyTolFils) {
      throw const FormatException(
        'الدفعة المقدمة لا يمكن أن تتجاوز إجمالي الفاتورة.',
      );
    }
  }

  /// مبلغ نقدي يُحسب للفاتورة.
  double _cashAmountForInvoice(Invoice invoice) {
    switch (invoice.type) {
      case InvoiceType.cash:
        return invoice.total;
      case InvoiceType.credit:
      case InvoiceType.installment:
        return invoice.advancePayment > 0 ? invoice.advancePayment : 0;
      case InvoiceType.delivery:
        return invoice.total;
      case InvoiceType.debtCollection:
      case InvoiceType.installmentCollection:
        return invoice.total;
      case InvoiceType.supplierPayment:
      case InvoiceType.openingDebt:
        return 0;
    }
  }

  /// مرتجع فاتورة آجلة: يُخصم من دينها المتبقي ولا يُصرف نقداً.
  /// يعيد المبلغ المخصوم فعلاً (لا يتجاوز المتبقي).
  Future<double> applyReturnToCreditInvoiceDebt(
    int originalInvoiceId,
    double amount,
  ) async {
    if (amount <= 0) return 0;
    final db = await database;
    final tenantId = await _resolveActiveTenantIdForLocalDb(db);
    return db.transaction<double>(
      (txn) => _applyReturnToCreditInvoiceDebtInTxn(
        txn,
        tenantId: tenantId,
        originalInvoiceId: originalInvoiceId,
        amountFils: _toFils(amount),
      ),
    );
  }

  /// إجمالي الفاتورة ومقدّمها بالفلس بنفس قاعدة [MoneySql]: الفلس إن كان أحدهما
  /// غير صفر، وإلا قيمة الدينار القديمة (العمودان افتراضيهما صفر لا فارغ).
  ({int totalFils, int advFils}) _invoiceTotalAndAdvanceFils(
    Map<String, Object?> r,
  ) {
    final tF = (r['totalFils'] as num?)?.toInt() ?? 0;
    final aF = (r['advancePaymentFils'] as num?)?.toInt() ?? 0;
    if (tF != 0 || aF != 0) return (totalFils: tF, advFils: aF);
    return (
      totalFils: _toFils((r['total'] as num?)?.toDouble() ?? 0),
      advFils: _toFils((r['advancePayment'] as num?)?.toDouble() ?? 0),
    );
  }

  Future<double> _applyReturnToCreditInvoiceDebtInTxn(
    DatabaseExecutor txn, {
    required int tenantId,
    required int originalInvoiceId,
    required int amountFils,
  }) async {
    if (amountFils <= 0) return 0;
    final rows = await txn.query(
      'invoices',
      columns: ['total', 'totalFils', 'advancePayment', 'advancePaymentFils'],
      where: 'id = ? AND tenantId = ? AND deleted_at IS NULL',
      whereArgs: [originalInvoiceId, tenantId],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    final m = _invoiceTotalAndAdvanceFils(rows.first);
    final remaining = m.totalFils - m.advFils;
    if (remaining <= 0) return 0;
    final apply = amountFils > remaining ? remaining : amountFils;
    final newAdv = m.advFils + apply;
    await txn.update(
      'invoices',
      {
        'advancePayment': newAdv / 1000.0,
        'advancePaymentFils': newAdv,
        // فاتورة قديمة بالدينار فقط: يُكتب إجماليها بالفلس أيضاً، وإلا يقرأ
        // MoneySql المقدّم بالفلس مقابل إجمالي صفر فيظهر الدين صفراً.
        'totalFils': m.totalFils,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ? AND tenantId = ?',
      whereArgs: [originalInvoiceId, tenantId],
    );
    return apply / 1000.0;
  }

  /// المتبقي من دين فاتورة آجلة (لعرضه قبل الاسترجاع).
  Future<double> creditInvoiceRemaining(int invoiceId) async {
    final db = await database;
    final tenantId = await _resolveActiveTenantIdForLocalDb(db);
    final rows = await db.query(
      'invoices',
      columns: ['total', 'totalFils', 'advancePayment', 'advancePaymentFils'],
      where: 'id = ? AND tenantId = ? AND deleted_at IS NULL',
      whereArgs: [invoiceId, tenantId],
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    final m = _invoiceTotalAndAdvanceFils(rows.first);
    final rem = m.totalFils - m.advFils;
    return rem > 0 ? rem / 1000.0 : 0;
  }

  /// الرقم المحلي لفاتورة من معرّفها العالمي (المطبوع في QR الإيصال).
  /// نطاق المستأجر النشط فقط: رمز من محل آخر لا يجد شيئاً.
  Future<int?> getInvoiceIdByGlobalId(String globalId) async {
    final g = globalId.trim().toLowerCase();
    if (g.isEmpty) return null;
    final db = await database;
    final tenantId = await _resolveActiveTenantIdForLocalDb(db);
    final rows = await db.query(
      'invoices',
      columns: ['id'],
      where: 'lower(global_id) = ? AND tenantId = ? AND deleted_at IS NULL',
      whereArgs: [g, tenantId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['id'] as num?)?.toInt();
  }

  /// فاتورة واحدة مع بنودها (نطاق المستأجر النشط + غير محذوفة).
  Future<Invoice?> getInvoiceById(int id) async {
    final db = await database;
    final tenantId = await _resolveActiveTenantIdForLocalDb(db);
    final maps = await db.query(
      'invoices',
      where: 'id = ? AND tenantId = ? AND deleted_at IS NULL',
      whereArgs: [id, tenantId],
      limit: 1,
    );
    if (maps.isEmpty) return null;
    final invoiceMap = maps.first;
    final items = await db.query(
      'invoice_items',
      where: 'invoiceId = ?',
      whereArgs: [id],
    );
    return Invoice(
      id: invoiceMap['id'] as int?,
      customerName: invoiceMap['customerName'] as String,
      date: DateTime.parse(invoiceMap['date'] as String),
      type: invoiceTypeFromDb(invoiceMap['type']),
      items: items.map((i) => InvoiceItem.fromMap(i)).toList(),
      discount: _readMoneyWithFilsFallback(
        invoiceMap,
        filsKey: 'discountFils',
        legacyKey: 'discount',
      ),
      tax: _readMoneyWithFilsFallback(
        invoiceMap,
        filsKey: 'taxFils',
        legacyKey: 'tax',
      ),
      advancePayment: _readMoneyWithFilsFallback(
        invoiceMap,
        filsKey: 'advancePaymentFils',
        legacyKey: 'advancePayment',
      ),
      total: _readMoneyWithFilsFallback(
        invoiceMap,
        filsKey: 'totalFils',
        legacyKey: 'total',
      ),
      isReturned: invoiceMap['isReturned'] == 1,
      originalInvoiceId: invoiceMap['originalInvoiceId'] as int?,
      deliveryAddress: invoiceMap['deliveryAddress'] as String?,
      createdByUserName: invoiceMap['createdByUserName'] as String?,
      discountPercent: (invoiceMap['discountPercent'] as num?)?.toDouble() ?? 0,
      workShiftId: invoiceMap['workShiftId'] as int?,
      customerId: invoiceMap['customerId'] as int?,
      loyaltyDiscount: (invoiceMap['loyaltyDiscount'] as num?)?.toDouble() ?? 0,
      loyaltyPointsRedeemed:
          (invoiceMap['loyaltyPointsRedeemed'] as num?)?.toInt() ?? 0,
      loyaltyPointsEarned:
          (invoiceMap['loyaltyPointsEarned'] as num?)?.toInt() ?? 0,
      installmentInterestPct:
          (invoiceMap['installmentInterestPct'] as num?)?.toDouble() ?? 0,
      installmentPlannedMonths:
          (invoiceMap['installmentPlannedMonths'] as num?)?.toInt() ?? 0,
      installmentFinancedAmount:
          (invoiceMap['installmentFinancedAmount'] as num?)?.toDouble() ?? 0,
      installmentInterestAmount:
          (invoiceMap['installmentInterestAmount'] as num?)?.toDouble() ?? 0,
      installmentTotalWithInterest:
          (invoiceMap['installmentTotalWithInterest'] as num?)?.toDouble() ?? 0,
      installmentSuggestedMonthly:
          (invoiceMap['installmentSuggestedMonthly'] as num?)?.toDouble() ?? 0,
      globalId: (invoiceMap['global_id'] as String?)?.trim(),
      originalInvoiceGlobalId: invoiceMap['originalInvoiceGlobalId'] as String?,
      returnReason: invoiceMap['returnReason'] as String?,
      returnMeta: invoiceMap['returnMeta'] as String?,
    );
  }

  /// كل الفواتير (استعلام مجمّع لتفادي N+1).
  Future<List<Invoice>> getInvoices() async {
    final db = await database;
    final invoiceMaps = await db.query('invoices');
    if (invoiceMaps.isEmpty) return [];

    final ids = invoiceMaps.map((m) => m['id'] as int).toList();
    final itemsByInvoice = <int, List<Map<String, dynamic>>>{
      for (final id in ids) id: <Map<String, dynamic>>[],
    };

    const chunk = 400;
    for (var i = 0; i < ids.length; i += chunk) {
      final part = ids.sublist(i, min(i + chunk, ids.length));
      final ph = List.filled(part.length, '?').join(',');
      final rows = await db.rawQuery('''
        SELECT * FROM invoice_items
        WHERE invoiceId IN ($ph)
        ORDER BY invoiceId ASC, id ASC
        ''', part);
      for (final row in rows) {
        final iid = row['invoiceId'] as int;
        itemsByInvoice[iid]?.add(row);
      }
    }

    return invoiceMaps.map((invoiceMap) {
      final id = invoiceMap['id'] as int;
      final items = itemsByInvoice[id] ?? const <Map<String, dynamic>>[];
      return Invoice(
        id: invoiceMap['id'] as int?,
        customerName: invoiceMap['customerName'] as String,
        date: DateTime.parse(invoiceMap['date'] as String),
        type: invoiceTypeFromDb(invoiceMap['type']),
        items: items.map((i) => InvoiceItem.fromMap(i)).toList(),
        discount: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'discountFils',
          legacyKey: 'discount',
        ),
        tax: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'taxFils',
          legacyKey: 'tax',
        ),
        advancePayment: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'advancePaymentFils',
          legacyKey: 'advancePayment',
        ),
        total: _readMoneyWithFilsFallback(
          invoiceMap,
          filsKey: 'totalFils',
          legacyKey: 'total',
        ),
        isReturned: invoiceMap['isReturned'] == 1,
        originalInvoiceId: invoiceMap['originalInvoiceId'] as int?,
        deliveryAddress: invoiceMap['deliveryAddress'] as String?,
        createdByUserName: invoiceMap['createdByUserName'] as String?,
        discountPercent:
            (invoiceMap['discountPercent'] as num?)?.toDouble() ?? 0,
        workShiftId: invoiceMap['workShiftId'] as int?,
        customerId: invoiceMap['customerId'] as int?,
        loyaltyDiscount:
            (invoiceMap['loyaltyDiscount'] as num?)?.toDouble() ?? 0,
        loyaltyPointsRedeemed:
            (invoiceMap['loyaltyPointsRedeemed'] as num?)?.toInt() ?? 0,
        loyaltyPointsEarned:
            (invoiceMap['loyaltyPointsEarned'] as num?)?.toInt() ?? 0,
        installmentInterestPct:
            (invoiceMap['installmentInterestPct'] as num?)?.toDouble() ?? 0,
        installmentPlannedMonths:
            (invoiceMap['installmentPlannedMonths'] as num?)?.toInt() ?? 0,
        installmentFinancedAmount:
            (invoiceMap['installmentFinancedAmount'] as num?)?.toDouble() ?? 0,
        installmentInterestAmount:
            (invoiceMap['installmentInterestAmount'] as num?)?.toDouble() ?? 0,
        installmentTotalWithInterest:
            (invoiceMap['installmentTotalWithInterest'] as num?)?.toDouble() ??
            0,
        installmentSuggestedMonthly:
            (invoiceMap['installmentSuggestedMonthly'] as num?)?.toDouble() ??
            0,
      );
    }).toList();
  }
}

extension DbLocalTenant on DatabaseHelper {
  /// معرّف tenant للبيانات المحلية (فواتير، صندوق، ديون) — موحّد عبر الشاشات.
  Future<int> resolveLocalBusinessTenantId() async {
    final db = await database;
    return _resolveActiveTenantIdForLocalDb(db);
  }
}
