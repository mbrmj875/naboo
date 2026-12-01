import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../utils/iqd_money.dart';
import '../cloud_sync_service.dart';
import '../database_helper.dart';
import '../product_repository.dart';
import '../tenant_context_service.dart';
import 'purchase_cost_math.dart';
import 'purchase_list_repository.dart';
import 'stock_engine.dart';

/// طريقة دفع مصروف القائمة (قرار 3).
enum CostPayMode {
  cash('نقداً من الصندوق'),
  account('على حساب مورد'),
  outside('من خارج المحل');

  const CostPayMode(this.label);
  final String label;

  static CostPayMode parse(Object? v) => CostPayMode.values.firstWhere(
        (e) => e.name == v?.toString(),
        orElse: () => CostPayMode.cash,
      );
}

/// مصروف على قائمة مشتريات: نقل، عمال، جمرك...
class PurchaseCost {
  PurchaseCost({
    String? globalId,
    required this.listGid,
    required this.typeName,
    required this.amount,
    this.payMode = CostPayMode.cash,
    this.creditorSupplierId,
    this.creditorName,
    Set<String>? excluded,
    this.note,
    DateTime? costDate,
    this.phase = 'pre',
    this.status = 'draft',
    this.expenseId,
    this.billId,
    this.capitalized = 0,
    this.expensed = 0,
    this.createdBy,
    this.deletedAt,
    this.deletedBy,
  })  : globalId = globalId ?? const Uuid().v4(),
        excluded = excluded ?? <String>{},
        costDate = costDate ?? DateTime.now();

  final String globalId;
  final String listGid;
  String typeName;
  double amount;
  CostPayMode payMode;
  int? creditorSupplierId;
  String? creditorName;

  /// سطور القائمة المستثناة من هذا المصروف (قرار 6).
  Set<String> excluded;
  String? note;
  DateTime costDate;

  /// pre: أُضيف قبل الاستلام فيدخل الإذن بالكلفة الواصلة.
  /// late: بعد الاستلام فيُوزَّع على ما بقي من البضاعة.
  final String phase;

  /// draft | expensed (كُتب المصروف) | posted (اكتمل الدائن أيضاً)
  String status;
  int? expenseId;
  int? billId;

  /// ما دخل في كلفة البضاعة، وما صار مصروفاً عادياً (بالدينار).
  double capitalized;
  double expensed;
  final String? createdBy;
  final DateTime? deletedAt;
  final String? deletedBy;

  bool get isDeleted => deletedAt != null;
  bool get isPosted => status == 'posted';

  int get amountFils => IqdMoney.toFils(amount);

  Map<String, Object?> toRow(int tenantId) => {
        'global_id': globalId,
        'list_global_id': listGid,
        'tenantId': tenantId,
        'type_name': typeName,
        'amount': amount,
        'pay_mode': payMode.name,
        'creditor_supplier_id': creditorSupplierId,
        'creditor_name': creditorName,
        'excluded_lines': jsonEncode(excluded.toList()),
        'note': note,
        'cost_date': costDate.toIso8601String(),
        'phase': phase,
        'status': status,
        'expense_id': expenseId,
        'bill_id': billId,
        'capitalized': capitalized,
        'expensed': expensed,
        'created_by': createdBy,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      };

  static PurchaseCost fromRow(Map<String, Object?> r) {
    Set<String> ex = {};
    try {
      final raw = r['excluded_lines']?.toString();
      if (raw != null && raw.isNotEmpty) {
        ex = (jsonDecode(raw) as List).map((e) => e.toString()).toSet();
      }
    } catch (_) {}
    return PurchaseCost(
      globalId: (r['global_id'] ?? '').toString(),
      listGid: (r['list_global_id'] ?? '').toString(),
      typeName: (r['type_name'] ?? '').toString(),
      amount: (r['amount'] as num?)?.toDouble() ?? 0,
      payMode: CostPayMode.parse(r['pay_mode']),
      creditorSupplierId: (r['creditor_supplier_id'] as num?)?.toInt(),
      creditorName: r['creditor_name']?.toString(),
      excluded: ex,
      note: r['note']?.toString(),
      costDate: DateTime.tryParse((r['cost_date'] ?? '').toString()),
      phase: (r['phase'] ?? 'pre').toString(),
      status: (r['status'] ?? 'draft').toString(),
      expenseId: (r['expense_id'] as num?)?.toInt(),
      billId: (r['bill_id'] as num?)?.toInt(),
      capitalized: (r['capitalized'] as num?)?.toDouble() ?? 0,
      expensed: (r['expensed'] as num?)?.toDouble() ?? 0,
      createdBy: r['created_by']?.toString(),
      deletedAt: DateTime.tryParse((r['deletedAt'] ?? '').toString()),
      deletedBy: r['deleted_by']?.toString(),
    );
  }

  CostItem toItem() =>
      CostItem(gid: globalId, amountFils: amountFils, excluded: excluded);
}

/// أثر مصروف بعد الاستلام قبل حفظه: «يُضاف X للكلفة، وY مصروف».
class LateCostPreview {
  const LateCostPreview({required this.capitalized, required this.expensed});
  final double capitalized;
  final double expensed;
}

/// مصاريف قائمة المشتريات وتوزيعها على الأصناف (الكلفة الواصلة).
class PurchaseCostsRepository {
  PurchaseCostsRepository._();
  static final PurchaseCostsRepository instance = PurchaseCostsRepository._();

  static const typesTable = 'purchase_cost_types';
  static const costsTable = 'purchase_list_costs';
  static const allocTable = 'purchase_cost_allocations';

  /// فئة المصروفات التي تُكتب فيها كل مصاريف القوائم.
  static const expenseCategory = 'مصاريف الشراء';

  static const builtinTypes = [
    'نقل',
    'عمال تحميل وتنزيل',
    'جمرك',
    'تخليص',
    'أخرى',
  ];

  final DatabaseHelper _db = DatabaseHelper();
  int get _tid => TenantContextService.instance.activeTenantId;

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $typesTable (
        global_id TEXT PRIMARY KEY,
        tenantId INTEGER NOT NULL DEFAULT 1,
        name TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        updatedAt TEXT NOT NULL,
        deletedAt TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $costsTable (
        global_id TEXT PRIMARY KEY,
        list_global_id TEXT NOT NULL,
        tenantId INTEGER NOT NULL DEFAULT 1,
        type_name TEXT NOT NULL,
        amount REAL NOT NULL DEFAULT 0,
        pay_mode TEXT NOT NULL DEFAULT 'cash',
        creditor_supplier_id INTEGER,
        creditor_name TEXT,
        excluded_lines TEXT,
        note TEXT,
        cost_date TEXT NOT NULL,
        phase TEXT NOT NULL DEFAULT 'pre',
        status TEXT NOT NULL DEFAULT 'draft',
        expense_id INTEGER,
        bill_id INTEGER,
        capitalized REAL NOT NULL DEFAULT 0,
        expensed REAL NOT NULL DEFAULT 0,
        created_by TEXT,
        updatedAt TEXT NOT NULL,
        deletedAt TEXT,
        deleted_by TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_purchase_list_costs_list '
      'ON $costsTable(list_global_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $allocTable (
        global_id TEXT PRIMARY KEY,
        tenantId INTEGER NOT NULL DEFAULT 1,
        cost_global_id TEXT NOT NULL,
        list_global_id TEXT NOT NULL,
        line_global_id TEXT NOT NULL,
        product_id INTEGER,
        kind TEXT NOT NULL,
        share REAL NOT NULL DEFAULT 0,
        capitalized REAL NOT NULL DEFAULT 0,
        expensed REAL NOT NULL DEFAULT 0,
        remaining REAL NOT NULL DEFAULT 0,
        qty_before REAL,
        avg_before REAL,
        avg_after REAL,
        created_at TEXT NOT NULL,
        updatedAt TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_purchase_cost_alloc_cost '
      'ON $allocTable(cost_global_id)',
    );
    // عمودا المصروف: تقارير الربح تقرأ `capitalized_amount` حتى قبل فتح
    // شاشة المصروفات، فيُضاف هنا مع جداول القائمة عند فتح القاعدة.
    final t = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name='expenses'",
    );
    if (t.isNotEmpty) {
      final cols = (await db.rawQuery('PRAGMA table_info(expenses)'))
          .map((r) => r['name'].toString())
          .toSet();
      if (!cols.contains('purchase_cost_gid')) {
        await db.execute('ALTER TABLE expenses ADD COLUMN purchase_cost_gid TEXT');
      }
      if (!cols.contains('capitalized_amount')) {
        await db.execute(
          'ALTER TABLE expenses ADD COLUMN capitalized_amount REAL NOT NULL DEFAULT 0',
        );
      }
    }
  }

  Future<Database> _open() async {
    final db = await _db.database;
    await PurchaseListRepository.ensureSchema(db);
    return db;
  }

  // ── الأنواع (قرار 5) ─────────────────────────────────────────────────────

  Future<List<String>> typeNames() async {
    final db = await _open();
    final rows = await db.query(
      typesTable,
      columns: ['name'],
      where: 'tenantId = ? AND deletedAt IS NULL',
      whereArgs: [_tid],
      orderBy: 'sort_order, name',
    );
    final added = [for (final r in rows) r['name'].toString()];
    return [
      ...builtinTypes.where((b) => b != 'أخرى'),
      ...added.where((a) => !builtinTypes.contains(a)),
      'أخرى',
    ];
  }

  Future<void> addType(String name) async {
    final n = name.trim();
    if (n.isEmpty || builtinTypes.contains(n)) return;
    final db = await _open();
    final ex = await db.query(
      typesTable,
      where: 'tenantId = ? AND name = ? AND deletedAt IS NULL',
      whereArgs: [_tid, n],
      limit: 1,
    );
    if (ex.isNotEmpty) return;
    await db.insert(typesTable, {
      'global_id': const Uuid().v4(),
      'tenantId': _tid,
      'name': n,
      'sort_order': 100,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    });
  }

  // ── المصاريف ─────────────────────────────────────────────────────────────

  Future<List<PurchaseCost>> costs(
    String listGid, {
    bool includeDeleted = false,
  }) async {
    final db = await _open();
    final rows = await db.query(
      costsTable,
      where: 'list_global_id = ?${includeDeleted ? '' : ' AND deletedAt IS NULL'}',
      whereArgs: [listGid],
      orderBy: 'cost_date, rowid',
    );
    return rows.map(PurchaseCost.fromRow).toList();
  }

  /// مصروف على قائمة مسودة: يُحفظ ولا يمس شيئاً حتى «حفظ واستلام».
  Future<void> saveDraftCost(PurchaseCost c) async {
    if (c.amount <= 0) throw ArgumentError('اكتب مبلغ المصروف');
    if (c.payMode == CostPayMode.account && c.creditorSupplierId == null) {
      throw ArgumentError('اختر المورد الدائن');
    }
    final db = await _open();
    await db.insert(
      costsTable,
      c.toRow(_tid),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteDraftCost(String gid) async {
    final db = await _open();
    await db.delete(
      costsTable,
      where: "global_id = ? AND status = 'draft' AND phase = 'pre'",
      whereArgs: [gid],
    );
  }

  /// حصة كل سطر من المصاريف (بالفلس).
  static Map<String, int> sharesFils(
    List<PurchaseLine> lines,
    List<PurchaseCost> costs,
  ) =>
      PurchaseCostMath.allocate(
        [for (final c in costs) c.toItem()],
        [for (final l in lines) costLine(l)],
      );

  static CostLine costLine(PurchaseLine l) => CostLine(
        gid: l.globalId,
        qty: l.qty,
        unitCostFils: IqdMoney.toFils(l.unitCost),
      );

  /// الكلفة الواصلة للوحدة لكل سطر (بالدينار).
  static Map<String, double> landedUnitCosts(
    List<PurchaseLine> lines,
    List<PurchaseCost> costs,
  ) {
    final s = sharesFils(lines, costs);
    return {
      for (final l in lines)
        l.globalId: IqdMoney.fromFils(
          PurchaseCostMath.landedUnitFils(costLine(l), s[l.globalId] ?? 0),
        ),
    };
  }

  Future<int> _categoryId(DatabaseExecutor db) async {
    final r = await db.query(
      'expense_categories',
      columns: ['id', 'isActive'],
      where: 'tenantId = ? AND name = ?',
      whereArgs: [_tid, expenseCategory],
      limit: 1,
    );
    if (r.isNotEmpty) {
      final id = (r.first['id'] as num).toInt();
      if (((r.first['isActive'] as num?)?.toInt() ?? 1) != 1) {
        await db.update('expense_categories', {'isActive': 1},
            where: 'id = ?', whereArgs: [id]);
      }
      return id;
    }
    return db.insert('expense_categories', {
      'global_id': const Uuid().v4(),
      'tenantId': _tid,
      'name': expenseCategory,
      'sortOrder': 50,
      'isActive': 1,
      'createdAt': DateTime.now().toIso8601String(),
    });
  }

  Future<void> _ensureExpenseTables(Database db) async {
    await ensureExpensesSchema(db);
    await ensureCashLedgerGlobalIdSchema(db);
  }

  String _describe(PurchaseCost c, PurchaseList list) {
    final who = list.supplierName.trim().isEmpty
        ? ''
        : ' — ${list.supplierName.trim()}';
    final note = (c.note ?? '').trim().isEmpty ? '' : ' (${c.note!.trim()})';
    return '${c.typeName} على قائمة مشتريات$who$note';
  }

  /// يكتب الدائن (فاتورة مورد) إن كان «على الحساب». خطوة مستقلة تُعاد إن
  /// انقطعت، كما في «إكمال فاتورة المورد».
  Future<void> _postCreditor(PurchaseCost c, PurchaseList list, String actor) async {
    if (c.payMode != CostPayMode.account || c.billId != null) {
      await _setStatus(c, 'posted');
      return;
    }
    final billId = await _db.insertSupplierBill(
      supplierId: c.creditorSupplierId!,
      amount: c.amount,
      note: _describe(c, list),
      createdByUserName: actor,
      linkedStockVoucherId: list.voucherId,
    );
    c.billId = billId;
    final db = await _open();
    await db.update(
      costsTable,
      {'bill_id': billId, 'status': 'posted', 'updatedAt': _now()},
      where: 'global_id = ?',
      whereArgs: [c.globalId],
    );
    c.status = 'posted';
  }

  Future<void> _setStatus(PurchaseCost c, String status) async {
    if (c.status == status) return;
    final db = await _open();
    await db.update(
      costsTable,
      {'status': status, 'updatedAt': _now()},
      where: 'global_id = ?',
      whereArgs: [c.globalId],
    );
    c.status = status;
  }

  static String _now() => DateTime.now().toUtc().toIso8601String();

  /// بعد إذن الاستلام: يكتب مصروف كل مصروف «قبل الاستلام» بفئة «مصاريف الشراء»
  /// وقد دخل كله في الكلفة، ثم دائنه. لا يكرر ما كُتب (يُكمل نفسه).
  Future<({bool ok, String message})> postPreCosts(
    PurchaseList list,
    List<PurchaseLine> lines, {
    required String actor,
  }) async {
    final all = await costs(list.globalId);
    final pre = all.where((c) => c.phase == 'pre').toList();
    if (pre.isEmpty) return (ok: true, message: '');
    final db = await _open();
    await _ensureExpenseTables(db);
    final byLine = {for (final l in lines) l.globalId: l};
    try {
      for (final c in pre) {
        if (c.status == 'draft') {
          final shares = PurchaseCostMath.allocateOne(
            c.toItem(),
            [for (final l in lines) costLine(l)],
          );
          await db.transaction((txn) async {
            final cat = await _categoryId(txn);
            final now = _now();
            for (final e in shares.entries) {
              final l = byLine[e.key]!;
              await txn.insert(allocTable, {
                'global_id': const Uuid().v4(),
                'tenantId': _tid,
                'cost_global_id': c.globalId,
                'list_global_id': list.globalId,
                'line_global_id': l.globalId,
                'product_id': l.productId,
                'kind': 'receive',
                'share': IqdMoney.fromFils(e.value),
                'capitalized': IqdMoney.fromFils(e.value),
                'expensed': 0,
                'remaining': l.qty,
                'created_at': now,
                'updatedAt': now,
              });
            }
            final expenseId = await _db.insertExpense(
              categoryId: cat,
              amount: c.amount,
              occurredAt: list.listDate,
              status: 'paid',
              description: _describe(c, list),
              affectsCash: c.payMode == CostPayMode.cash,
              tenantId: _tid,
              purchaseCostGid: c.globalId,
              capitalizedAmount: c.amount,
              inTxn: txn,
            );
            await txn.update(
              costsTable,
              {
                'expense_id': expenseId,
                'status': 'expensed',
                'capitalized': c.amount,
                'expensed': 0,
                'updatedAt': now,
              },
              where: 'global_id = ?',
              whereArgs: [c.globalId],
            );
            c.expenseId = expenseId;
            c.status = 'expensed';
          });
        }
        if (c.status == 'expensed') await _postCreditor(c, list, actor);
      }
    } catch (e) {
      return (
        ok: false,
        message: 'استُلمت البضاعة، لكن مصاريف القائمة لم تكتمل: $e. '
            'افتح القائمة واضغط «إكمال».',
      );
    }
    CloudSyncService.instance.scheduleSyncSoon();
    return (ok: true, message: '');
  }

  /// مصاريف لم تكتمل كتابتها بعد الاستلام (انقطاع).
  Future<bool> hasPending(String listGid) async {
    final all = await costs(listGid);
    return all.any((c) => c.status != 'posted');
  }

  // ── بعد الاستلام (قرار 4) ────────────────────────────────────────────────

  Future<List<_LateLine>> _lateLines(
    DatabaseExecutor db,
    PurchaseCost c,
    List<PurchaseLine> lines,
  ) async {
    final shares = PurchaseCostMath.allocateOne(
      c.toItem(),
      [for (final l in lines) costLine(l)],
    );
    final byLine = {for (final l in lines) l.globalId: l};
    final out = <_LateLine>[];
    for (final e in shares.entries) {
      final l = byLine[e.key]!;
      final pid = l.productId;
      if (pid == null) continue;
      final b = await StockEngine.balances(db, pid);
      out.add(_LateLine(
        line: l,
        onHand: b.shop + b.store,
        share: PurchaseCostMath.late(
          shareFils: e.value,
          lineQty: l.qty,
          onHand: b.shop + b.store,
          avgCost: b.avgCost,
        ),
      ));
    }
    return out;
  }

  /// يحسب أثر مصروف متأخر قبل حفظه.
  Future<LateCostPreview> previewLate(PurchaseCost c) async {
    final db = await _open();
    final lines = await PurchaseListRepository.instance.lines(c.listGid);
    final ls = await _lateLines(db, c, lines);
    var cap = 0, exp = 0;
    for (final l in ls) {
      cap += l.share.capitalizedFils;
      exp += l.share.expensedFils;
    }
    return LateCostPreview(
      capitalized: IqdMoney.fromFils(cap),
      expensed: IqdMoney.fromFils(exp),
    );
  }

  /// مصروف بعد الاستلام: يرفع كلفة ما بقي من بضاعة القائمة، وحصة ما بيع
  /// مصروف عادي. ربح البيع القديم لا يتغير.
  Future<({bool ok, String message})> addLateCost(
    PurchaseCost c, {
    required String actor,
  }) async {
    if (c.amount <= 0) return (ok: false, message: 'اكتب مبلغ المصروف');
    if (c.payMode == CostPayMode.account && c.creditorSupplierId == null) {
      return (ok: false, message: 'اختر المورد الدائن');
    }
    final list = await PurchaseListRepository.instance.getList(c.listGid);
    if (list == null) return (ok: false, message: 'القائمة غير موجودة');
    if (list.isDraft) {
      await saveDraftCost(c);
      return (ok: true, message: '');
    }
    final lines = await PurchaseListRepository.instance.lines(c.listGid);
    final db = await _open();
    await _ensureExpenseTables(db);
    final products = ProductRepository();
    final late = PurchaseCost(
      globalId: c.globalId,
      listGid: c.listGid,
      typeName: c.typeName,
      amount: c.amount,
      payMode: c.payMode,
      creditorSupplierId: c.creditorSupplierId,
      creditorName: c.creditorName,
      excluded: c.excluded,
      note: c.note,
      costDate: c.costDate,
      phase: 'late',
      createdBy: actor,
    );
    try {
      await db.transaction((txn) async {
        final ls = await _lateLines(txn, late, lines);
        var cap = 0, exp = 0;
        final now = _now();
        for (final l in ls) {
          final pid = l.line.productId!;
          cap += l.share.capitalizedFils;
          exp += l.share.expensedFils;
          if ((l.share.avgAfter - l.share.avgBefore).abs() > 1e-9) {
            await txn.update(
              'products',
              {'buyPrice': l.share.avgAfter, 'updatedAt': now},
              where: 'id = ?',
              whereArgs: [pid],
            );
            await products.enqueueProductUpdateIn(txn, pid);
          }
          await txn.insert(allocTable, {
            'global_id': const Uuid().v4(),
            'tenantId': _tid,
            'cost_global_id': late.globalId,
            'list_global_id': late.listGid,
            'line_global_id': l.line.globalId,
            'product_id': pid,
            'kind': 'late',
            'share': IqdMoney.fromFils(l.share.shareFils),
            'capitalized': IqdMoney.fromFils(l.share.capitalizedFils),
            'expensed': IqdMoney.fromFils(l.share.expensedFils),
            'remaining': l.share.remaining,
            'qty_before': l.onHand,
            'avg_before': l.share.avgBefore,
            'avg_after': l.share.avgAfter,
            'created_at': now,
            'updatedAt': now,
          });
        }
        late.capitalized = IqdMoney.fromFils(cap);
        late.expensed = IqdMoney.fromFils(exp);
        late.status = 'expensed';
        await txn.insert(costsTable, late.toRow(_tid));
        final cat = await _categoryId(txn);
        final expenseId = await _db.insertExpense(
          categoryId: cat,
          amount: late.amount,
          occurredAt: late.costDate,
          status: 'paid',
          description: _describe(late, list),
          affectsCash: late.payMode == CostPayMode.cash,
          tenantId: _tid,
          purchaseCostGid: late.globalId,
          capitalizedAmount: late.capitalized,
          inTxn: txn,
        );
        late.expenseId = expenseId;
        await txn.update(
          costsTable,
          {'expense_id': expenseId},
          where: 'global_id = ?',
          whereArgs: [late.globalId],
        );
      });
      await _postCreditor(late, list, actor);
    } catch (e) {
      return (ok: false, message: 'تعذّر حفظ المصروف: $e');
    }
    CloudSyncService.instance.scheduleSyncSoon();
    return (ok: true, message: '');
  }

  /// حذف مصروف بعد الاستلام (للمالك): يعكس ما بقي في الكلفة، ويعيد الدفع
  /// (الصندوق أو دين المورد)، ويبقى المصروف في السجل بعلامة «محذوف».
  Future<({bool ok, String message})> deletePostedCost(
    String gid, {
    required String actor,
  }) async {
    final db = await _open();
    final rows = await db.query(costsTable,
        where: 'global_id = ? AND deletedAt IS NULL',
        whereArgs: [gid],
        limit: 1);
    if (rows.isEmpty) return (ok: false, message: 'المصروف غير موجود');
    final c = PurchaseCost.fromRow(rows.first);
    if (c.status == 'draft') {
      await deleteDraftCost(gid);
      return (ok: true, message: '');
    }
    final list = await PurchaseListRepository.instance.getList(c.listGid);
    if (list == null) return (ok: false, message: 'القائمة غير موجودة');
    await _ensureExpenseTables(db);
    final products = ProductRepository();
    try {
      var soldFils = 0;
      await db.transaction((txn) async {
        final allocs = await txn.query(allocTable,
            where: "cost_global_id = ? AND kind IN ('receive','late')",
            whereArgs: [gid]);
        final now = _now();
        for (final a in allocs) {
          final pid = (a['product_id'] as num?)?.toInt();
          if (pid == null) continue;
          final capFils =
              IqdMoney.toFils((a['capitalized'] as num?)?.toDouble() ?? 0);
          final b = await StockEngine.balances(txn, pid);
          final onHand = b.shop + b.store;
          final r = PurchaseCostMath.reverse(
            capitalizedFils: capFils,
            remaining: (a['remaining'] as num?)?.toDouble() ?? 0,
            onHand: onHand,
            avgCost: b.avgCost,
          );
          soldFils += r.soldFils;
          if ((r.avgAfter - b.avgCost).abs() > 1e-9) {
            await txn.update('products', {'buyPrice': r.avgAfter, 'updatedAt': now},
                where: 'id = ?', whereArgs: [pid]);
            await products.enqueueProductUpdateIn(txn, pid);
          }
          await txn.insert(allocTable, {
            'global_id': const Uuid().v4(),
            'tenantId': _tid,
            'cost_global_id': gid,
            'list_global_id': c.listGid,
            'line_global_id': a['line_global_id'],
            'product_id': pid,
            'kind': 'reverse',
            'share': -((a['share'] as num?)?.toDouble() ?? 0),
            'capitalized': -IqdMoney.fromFils(r.heldFils),
            'expensed': -IqdMoney.fromFils(r.soldFils),
            'remaining': 0,
            'qty_before': onHand,
            'avg_before': b.avgCost,
            'avg_after': r.avgAfter,
            'created_at': now,
            'updatedAt': now,
          });
        }
        await txn.update(
          costsTable,
          {'deletedAt': now, 'deleted_by': actor, 'updatedAt': now},
          where: 'global_id = ?',
          whereArgs: [gid],
        );
      });
      // الصندوق: حذف المصروف يحذف قيده فيعود المبلغ.
      if (c.expenseId != null) {
        await _db.deleteExpense(id: c.expenseId!, tenantId: _tid);
      }
      // ما بيع بالكلفة الأعلى منذ التوزيع يعود للربح: قيد تصحيح لا يمس الصندوق.
      if (soldFils > 0) {
        final sold = IqdMoney.fromFils(soldFils);
        final cat = await _categoryId(db);
        await _db.insertExpense(
          categoryId: cat,
          amount: sold,
          occurredAt: DateTime.now(),
          status: 'paid',
          description: 'تصحيح ربح: حذف «${c.typeName}» من قائمة مشتريات',
          affectsCash: false,
          tenantId: _tid,
          purchaseCostGid: gid,
          capitalizedAmount: sold * 2,
        );
      }
      // دين المورد: قيد يُنقص كشف حسابه بالمبلغ، بلا صندوق.
      if (c.payMode == CostPayMode.account &&
          c.billId != null &&
          c.creditorSupplierId != null) {
        await _db.recordSupplierPayout(
          supplierId: c.creditorSupplierId!,
          amount: c.amount,
          note: 'إلغاء: ${_describe(c, list)}',
          affectsCash: false,
          recordedByUserName: actor,
        );
      }
    } catch (e) {
      return (ok: false, message: 'تعذّر حذف المصروف: $e');
    }
    CloudSyncService.instance.scheduleSyncSoon();
    return (ok: true, message: '');
  }

  /// آخر كلفة واصلة للصنف من قائمة مستلمة (لبطاقة الصنف).
  Future<({double landed, String listGid, DateTime date})?> lastLandedCost(
    int productId,
  ) async {
    final db = await _open();
    final r = await db.rawQuery('''
      SELECT l.global_id AS lg, l.list_date AS d, ln.qty AS q,
             ln.unit_cost AS u, ln.global_id AS lineg
      FROM ${PurchaseListRepository.linesTable} ln
      JOIN ${PurchaseListRepository.listsTable} l
        ON l.global_id = ln.list_global_id
      WHERE ln.product_id = ? AND l.status = 'received' AND l.deletedAt IS NULL
      ORDER BY l.received_at DESC LIMIT 1
    ''', [productId]);
    if (r.isEmpty) return null;
    final m = r.first;
    final qty = (m['q'] as num?)?.toDouble() ?? 0;
    final unit = (m['u'] as num?)?.toDouble() ?? 0;
    final s = await db.rawQuery('''
      SELECT COALESCE(SUM(a.share), 0) AS s
      FROM $allocTable a
      JOIN $costsTable c ON c.global_id = a.cost_global_id
      WHERE a.line_global_id = ? AND a.kind IN ('receive','late')
        AND c.deletedAt IS NULL
    ''', [m['lineg']]);
    final share = (s.first['s'] as num?)?.toDouble() ?? 0;
    return (
      landed: qty <= 1e-9 ? unit : unit + share / qty,
      listGid: m['lg'].toString(),
      date: DateTime.tryParse(m['d'].toString()) ?? DateTime.now(),
    );
  }

  /// تقرير «مصاريف الشراء» بالنوع لفترة: المجموع، وما دخل كلفة البضاعة،
  /// وما صار مصروفاً عادياً. المسودات والمحذوفة خارجه.
  Future<List<PurchaseCostTypeTotal>> totalsByType(
    DateTime from,
    DateTime to,
  ) async {
    final db = await DatabaseHelper().database;
    await ensureSchema(db);
    final tid = TenantContextService.instance.activeTenantId;
    final rows = await db.rawQuery(
      '''
      SELECT type_name AS t,
             COUNT(*) AS n,
             SUM(amount) AS amount,
             SUM(capitalized) AS cap,
             SUM(expensed) AS exp,
             SUM(CASE WHEN pay_mode = 'cash' THEN amount ELSE 0 END) AS cash,
             SUM(CASE WHEN pay_mode = 'account' THEN amount ELSE 0 END) AS acc
      FROM $costsTable
      WHERE tenantId = ? AND deletedAt IS NULL AND status != 'draft'
        AND cost_date >= ? AND cost_date < ?
      GROUP BY type_name
      ORDER BY SUM(amount) DESC
      ''',
      [tid, _day(from), _day(to.add(const Duration(days: 1)))],
    );
    double d(Object? v) => (v as num?)?.toDouble() ?? 0;
    return [
      for (final r in rows)
        PurchaseCostTypeTotal(
          typeName: (r['t'] ?? '').toString(),
          count: (r['n'] as num?)?.toInt() ?? 0,
          amount: d(r['amount']),
          capitalized: d(r['cap']),
          expensed: d(r['exp']),
          cash: d(r['cash']),
          onAccount: d(r['acc']),
        ),
    ];
  }

  static String _day(DateTime d) =>
      DateTime(d.year, d.month, d.day).toIso8601String().substring(0, 10);
}

class _LateLine {
  _LateLine({required this.line, required this.onHand, required this.share});
  final PurchaseLine line;
  final double onHand;
  final LateShare share;

}

class PurchaseCostTypeTotal {
  const PurchaseCostTypeTotal({
    required this.typeName,
    required this.count,
    required this.amount,
    required this.capitalized,
    required this.expensed,
    required this.cash,
    required this.onAccount,
  });

  final String typeName;
  final int count;
  final double amount;
  final double capitalized;
  final double expensed;
  final double cash;
  final double onAccount;
  double get outside => amount - cash - onAccount;
}
