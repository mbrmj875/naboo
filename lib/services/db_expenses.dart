part of 'database_helper.dart';

// ── المصروفات (Expenses) ────────────────────────────────────────────────────

/// مفتاح قيد الصندوق المرتبط بمصروف (ثابت لكل [expenseGlobalId]).
String _expenseCashLedgerGlobalId(String expenseGlobalId) =>
    '${expenseGlobalId}_cash';

Map<String, dynamic>? _cashLedgerEntryForExpenseRpc({
  required String expenseGlobalId,
  required int tenantId,
  required double amount,
  required String descriptionLine,
  required DateTime occurredAt,
  required int? workShiftId,
  required String updatedAtIso,
}) {
  final ledgerGid = _expenseCashLedgerGlobalId(expenseGlobalId);
  final fils = -(amount.abs() * 1000).round();
  return {
    'global_id': ledgerGid,
    'expense_global_id': expenseGlobalId,
    'tenantId': tenantId,
    'transactionType': 'expense_out',
    'amount': -amount.abs(),
    'amountFils': fils,
    'description': descriptionLine,
    'invoiceId': null,
    'workShiftId': workShiftId,
    'work_shift_global_id': null,
    'createdAt': occurredAt.toIso8601String(),
    'updatedAt': updatedAtIso,
  };
}

/// ترحيل أعمدة المصروفات/التصنيفات. تجنّب `UNIQUE` داخل `ADD COLUMN` لأن بعض
/// محركات SQLite (مثل Darwin في macOS/iOS) ترفض الصيغة وتفشل بصمت إذا تُمسَك الأخطاء.
Future<void> ensureExpensesSchema(Database db) async {
  // كان يُعاد فحص الجداول (PRAGMA و ALTER) في كل قراءة؛ مرة واحدة لكل قاعدة تكفي.
  if (_expensesSchemaReady[db] == true) return;
  await _ensureExpensesSchemaOnce(db);
  _expensesSchemaReady[db] = true;
}

final Expando<bool> _expensesSchemaReady = Expando<bool>('expensesSchemaReady');

Future<void> _ensureExpensesSchemaOnce(Database db) async {
  await db.execute('''
    CREATE TABLE IF NOT EXISTS expense_categories (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      global_id TEXT UNIQUE,
      tenantId INTEGER NOT NULL DEFAULT 1,
      name TEXT NOT NULL,
      sortOrder INTEGER NOT NULL DEFAULT 0,
      isActive INTEGER NOT NULL DEFAULT 1,
      createdAt TEXT NOT NULL,
      UNIQUE(tenantId, name)
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS expenses (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      global_id TEXT UNIQUE,
      tenantId INTEGER NOT NULL DEFAULT 1,
      categoryId INTEGER NOT NULL,
      amount REAL NOT NULL CHECK(amount > 0),
      occurredAt TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'paid' CHECK(status IN ('paid','pending')),
      description TEXT,
      createdAt TEXT NOT NULL,
      updatedAt TEXT,
      FOREIGN KEY(categoryId) REFERENCES expense_categories(id) ON DELETE RESTRICT
    )
  ''');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS sync_queue (
      mutation_id TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      operation TEXT NOT NULL,
      payload TEXT NOT NULL,
      created_at TEXT NOT NULL,
      status TEXT NOT NULL DEFAULT 'pending',
      synced_at TEXT,
      retry_count INTEGER NOT NULL DEFAULT 0,
      last_error TEXT,
      last_attempt_at TEXT
    )
  ''');

  Future<void> addSyncQueueColumn(String col, String type) async {
    final rows = await db.rawQuery('PRAGMA table_info(sync_queue)');
    final exists = rows.any(
      (r) => (r['name']?.toString().toLowerCase() ?? '') == col.toLowerCase(),
    );
    if (!exists) {
      try {
        await db.execute('ALTER TABLE sync_queue ADD COLUMN $col $type');
      } catch (e, st) {
        AppLogger.error('DBMigrate', 'فشل sync_queue ADD $col', e, st);
      }
    }
  }

  await addSyncQueueColumn('last_attempt_at', 'TEXT');

  Future<void> addExpenseColumn(String col, String type) async {
    final rows = await db.rawQuery('PRAGMA table_info(expenses)');
    final exists = rows.any(
      (r) => (r['name']?.toString().toLowerCase() ?? '') == col.toLowerCase(),
    );
    if (!exists) {
      try {
        await db.execute('ALTER TABLE expenses ADD COLUMN $col $type');
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint('[ensureExpensesSchema] ALTER expenses ADD $col failed: $e\n$st');
        }
      }
    }
  }

  Future<void> addExpenseCategoryColumn(String col, String type) async {
    final rows = await db.rawQuery('PRAGMA table_info(expense_categories)');
    final exists = rows.any(
      (r) => (r['name']?.toString().toLowerCase() ?? '') == col.toLowerCase(),
    );
    if (!exists) {
      try {
        await db.execute('ALTER TABLE expense_categories ADD COLUMN $col $type');
      } catch (e, st) {
        if (kDebugMode) {
          debugPrint(
            '[ensureExpensesSchema] ALTER expense_categories ADD $col failed: $e\n$st',
          );
        }
      }
    }
  }

  await addExpenseCategoryColumn('global_id', 'TEXT');
  await addExpenseColumn('global_id', 'TEXT');

  Future<bool> tableHasColumn(String table, String column) async {
    final cols = await db.rawQuery('PRAGMA table_info($table)');
    return cols.any(
      (r) => (r['name']?.toString().toLowerCase() ?? '') == column.toLowerCase(),
    );
  }

  Future<void> createPartialUniqueGlobalIdIndex({
    required String table,
    required String indexName,
  }) async {
    if (!await tableHasColumn(table, 'global_id')) {
      if (kDebugMode) {
        debugPrint(
          '[ensureExpensesSchema] skip index $indexName: no global_id column on $table '
          '(see ALTER logs above).',
        );
      }
      return;
    }
    try {
      await db.execute('''
        CREATE UNIQUE INDEX IF NOT EXISTS $indexName
        ON $table(global_id)
        WHERE global_id IS NOT NULL AND TRIM(global_id) != ''
      ''');
    } catch (e, st) {
      if (kDebugMode) {
        debugPrint(
          '[ensureExpensesSchema] CREATE INDEX $indexName failed: $e\n$st',
        );
      }
    }
  }

  await createPartialUniqueGlobalIdIndex(
    table: 'expense_categories',
    indexName: 'uq_expense_categories_global_id',
  );
  await createPartialUniqueGlobalIdIndex(
    table: 'expenses',
    indexName: 'uq_expenses_global_id',
  );

  await addExpenseColumn('employeeUserId', 'INTEGER');
  await addExpenseColumn('isRecurring', 'INTEGER NOT NULL DEFAULT 0');
  await addExpenseColumn('recurringDay', 'INTEGER');
  await addExpenseColumn('recurringOriginId', 'INTEGER');
  await addExpenseColumn('attachmentPath', 'TEXT');
  await addExpenseColumn('cashLedgerId', 'INTEGER');
  await addExpenseColumn('affectsCash', 'INTEGER NOT NULL DEFAULT 1');

  await addExpenseColumn('invoiceRef', 'TEXT');
  await addExpenseColumn('landlordOrProperty', 'TEXT');
  await addExpenseColumn('taxKind', 'TEXT');
  await addExpenseColumn('category_global_id', 'TEXT');
  // مصاريف قائمة المشتريات: الربط بالمصروف، وما دخل منه في كلفة البضاعة
  // فلا يُخصم من صافي الربح مرتين.
  await addExpenseColumn('purchase_cost_gid', 'TEXT');
  await addExpenseColumn('capitalized_amount', 'REAL NOT NULL DEFAULT 0');

  // خطة المصروفات م2: طريقة الدفع والاستحقاق والجدولة والراتب ومن سجّل.
  await addExpenseColumn('paymentSource', 'TEXT');
  await addExpenseColumn('supplierId', 'INTEGER');
  await addExpenseColumn('supplier_global_id', 'TEXT');
  await addExpenseColumn('supplier_bill_global_id', 'TEXT');
  await addExpenseColumn('dueDate', 'TEXT');
  await addExpenseColumn('paidAt', 'TEXT');
  await addExpenseColumn('schedule_global_id', 'TEXT');
  await addExpenseColumn('salaryKind', 'TEXT');
  await addExpenseColumn('createdByUserId', 'INTEGER');
  await addExpenseColumn('createdByName', 'TEXT');
  await addExpenseColumn('attachmentUrl', 'TEXT');
  await addExpenseCategoryColumn('kind', 'TEXT');
  await addExpenseCategoryColumn('icon', 'TEXT');
  await addExpenseCategoryColumn('color', 'TEXT');
  await addExpenseCategoryColumn('isSystem', 'INTEGER NOT NULL DEFAULT 0');
  await addExpenseCategoryColumn('updatedAt', 'TEXT');
  await addExpenseCategoryColumn('deleted_at', 'TEXT');

  await db.execute('''
    CREATE TABLE IF NOT EXISTS expense_schedules (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      global_id TEXT UNIQUE,
      tenantId INTEGER NOT NULL DEFAULT 1,
      categoryId INTEGER,
      category_global_id TEXT,
      amount REAL NOT NULL,
      description TEXT,
      period TEXT NOT NULL DEFAULT 'monthly',
      everyDays INTEGER,
      startDate TEXT NOT NULL,
      endDate TEXT,
      isActive INTEGER NOT NULL DEFAULT 1,
      paymentSource TEXT,
      supplierId INTEGER,
      employeeUserId INTEGER,
      salaryKind TEXT,
      invoiceRef TEXT,
      landlordOrProperty TEXT,
      lastDueDate TEXT,
      originExpenseId INTEGER,
      createdAt TEXT NOT NULL,
      updatedAt TEXT,
      deleted_at TEXT
    )
  ''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expenses_schedule ON expenses(schedule_global_id, dueDate)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expenses_status_due ON expenses(status, dueDate)',
  );

  // طريقة الدفع للمصروفات القديمة تُشتق من affectsCash مرة واحدة.
  try {
    await db.execute(
      "UPDATE expenses SET paymentSource = CASE WHEN IFNULL(affectsCash, 1) = 1 "
      "THEN 'cash' ELSE 'outside' END WHERE paymentSource IS NULL",
    );
    await db.execute(
      "UPDATE expenses SET paidAt = occurredAt "
      "WHERE paidAt IS NULL AND status = 'paid'",
    );
    await db.execute(
      "UPDATE expenses SET dueDate = substr(occurredAt, 1, 10) "
      "WHERE dueDate IS NULL AND status = 'pending'",
    );
  } catch (e, st) {
    AppLogger.error('ensureExpensesSchema', 'backfill paymentSource', e, st);
  }

  // Step 10 (soft-delete foundation): every read of `expenses` in
  // reports_repository.dart now filters by `deleted_at IS NULL`. Make sure
  // existing on-disk DBs gain the column (idempotent ALTER) and a partial
  // index so the filter stays cheap.
  await addExpenseColumn('deleted_at', 'TEXT');
  await addExpenseColumn('amountFils', 'INTEGER NOT NULL DEFAULT 0');
  if (await tableHasColumn('expenses', 'amountFils')) {
    try {
      await db.execute(
        "UPDATE expenses SET "
        "amountFils = CAST(ROUND(IFNULL(amount, 0) * 1000) AS INTEGER) "
        "WHERE IFNULL(amountFils, 0) = 0 AND IFNULL(amount, 0) > 0",
      );
    } catch (e, st) {
      AppLogger.error(
        'ensureExpensesSchema',
        'backfill expenses.amountFils',
        e,
        st,
      );
    }
  }
  try {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_expenses_deleted_at ON expenses(deleted_at)',
    );
  } catch (e, st) {
    if (kDebugMode) {
      debugPrint(
        '[ensureExpensesSchema] CREATE INDEX idx_expenses_deleted_at failed: $e\n$st',
      );
    }
  }

  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expenses_tenant_date ON expenses(tenantId, occurredAt)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expenses_category ON expenses(categoryId)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expenses_employee ON expenses(employeeUserId)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expenses_recurring ON expenses(isRecurring)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_expense_categories_tenant ON expense_categories(tenantId)',
  );

  // Seed defaults once.
  final rows = await db.rawQuery(
    'SELECT COUNT(*) AS c FROM expense_categories WHERE tenantId = 1',
  );
  final n = rows.isEmpty ? 0 : (rows.first['c'] as num?)?.toInt() ?? 0;
  if (n == 0) {
    final nowIso = DateTime.now().toIso8601String();
    var order = 0;
    for (final d in ExpenseKind.defaultCategories) {
      await db.insert(
        'expense_categories',
        {
          'tenantId': 1,
          'name': d.name,
          'kind': d.kind,
          'icon': d.icon,
          'sortOrder': ++order,
          'isActive': 1,
          'isSystem': d.kind == ExpenseKind.purchase ? 1 : 0,
          'createdAt': nowIso,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
  }

  // التصنيفات القائمة تبقى؛ نوعها يُعيَّن من اسمها مرة واحدة.
  try {
    final untyped = await db.query(
      'expense_categories',
      columns: ['id', 'name'],
      // «ضرائب» صُنّفت «عام» في نسخة أولى قبل أن يُعرف جمعها.
      where: "kind IS NULL OR (kind = 'general' AND name LIKE '%ضرائب%')",
    );
    for (final r in untyped) {
      final name = (r['name'] ?? '').toString();
      await db.update(
        'expense_categories',
        {'kind': ExpenseKind.fromName(name), 'icon': ExpenseKind.iconFor(name)},
        where: 'id = ?',
        whereArgs: [r['id']],
      );
    }
  } catch (e, st) {
    AppLogger.error('ensureExpensesSchema', 'backfill category kind', e, st);
  }
}

/// نوع تصنيف المصروف: يحدد حقوله وسلوكه، لا اسمه العربي (خطة المصروفات م2).
class ExpenseKind {
  ExpenseKind._();

  static const daily = 'daily';
  static const utility = 'utility';
  static const rent = 'rent';
  static const salary = 'salary';
  static const tax = 'tax';
  static const purchase = 'purchase';
  static const general = 'general';

  static const all = [daily, utility, rent, salary, tax, purchase, general];

  static String label(String? kind) => switch (kind) {
        daily => 'يومي',
        utility => 'خدمة (ماء، كهرباء)',
        rent => 'إيجار',
        salary => 'راتب',
        tax => 'ضريبة ورسوم',
        purchase => 'مصاريف شراء',
        _ => 'عام',
      };

  static const defaultCategories = <({String name, String kind, String icon})>[
    (name: 'إيجار', kind: rent, icon: 'home'),
    (name: 'رواتب', kind: salary, icon: 'people'),
    (name: 'مولدة', kind: utility, icon: 'bolt'),
    (name: 'كهرباء', kind: utility, icon: 'bolt'),
    (name: 'ماء', kind: utility, icon: 'water'),
    (name: 'غداء وضيافة', kind: daily, icon: 'food'),
    (name: 'نقل', kind: daily, icon: 'truck'),
    (name: 'صيانة معدات', kind: general, icon: 'build'),
    (name: 'تنظيف', kind: daily, icon: 'clean'),
    (name: 'ضرائب ورسوم', kind: tax, icon: 'bank'),
    (name: 'مصاريف شراء', kind: purchase, icon: 'cart'),
    (name: 'مصاريف متنوعة', kind: general, icon: 'box'),
  ];

  static String fromName(String name) {
    final n = name.trim();
    if (n.contains('راتب') || n.contains('رواتب') || n.contains('أجور')) {
      return salary;
    }
    if (n.contains('إيجار') || n.contains('ايجار')) return rent;
    if (n.contains('ضريب') || n.contains('ضرائب') || n.contains('رسوم')) {
      return tax;
    }
    if (n.contains('ماء') ||
        n.contains('كهرباء') ||
        n.contains('مولد') ||
        n.contains('انترنت') ||
        n.contains('إنترنت')) {
      return utility;
    }
    if (n.contains('شراء') || n.contains('شحن')) return purchase;
    if (n.contains('غداء') ||
        n.contains('ضيافة') ||
        n.contains('نقل') ||
        n.contains('تنظيف')) {
      return daily;
    }
    return general;
  }

  static String iconFor(String name) {
    final n = name.trim();
    if (n.contains('ماء')) return 'water';
    if (n.contains('كهرباء') || n.contains('مولد')) return 'bolt';
    if (n.contains('إيجار') || n.contains('ايجار')) return 'home';
    if (n.contains('راتب') || n.contains('رواتب')) return 'people';
    if (n.contains('ضريب') || n.contains('ضرائب') || n.contains('رسوم')) {
      return 'bank';
    }
    if (n.contains('غداء') || n.contains('ضيافة')) return 'food';
    if (n.contains('نقل') || n.contains('شحن')) return 'truck';
    if (n.contains('صيان')) return 'build';
    if (n.contains('تنظيف')) return 'clean';
    if (n.contains('شراء')) return 'cart';
    return 'box';
  }
}

/// من أين دُفع المصروف. القيم نفسها في خطة قوائم الشراء.
class ExpensePaySource {
  ExpensePaySource._();
  static const cash = 'cash';
  static const outside = 'outside';
  static const supplier = 'supplier';

  static String label(String? s) => switch (s) {
        outside => 'من خارج المحل',
        supplier => 'على حساب مورد',
        _ => 'من الصندوق',
      };

  static bool affectsCash(String? s) => (s ?? cash) == cash;
}

/// دورة المصروف المتكرر.
class ExpensePeriod {
  ExpensePeriod._();
  static const daily = 'daily';
  static const weekly = 'weekly';
  static const monthly = 'monthly';
  static const yearly = 'yearly';
  static const everyDays = 'every_days';

  static const all = [daily, weekly, monthly, yearly, everyDays];

  static String label(String? p, {int? every}) => switch (p) {
        daily => 'يومي',
        weekly => 'أسبوعي',
        yearly => 'سنوي',
        everyDays => 'كل ${every ?? 1} يوم',
        _ => 'شهري',
      };

  /// موعد الاستحقاق التالي بعد [last] (أو أول موعد منذ [start]).
  static DateTime next(String period, DateTime start, DateTime? last,
      {int? every}) {
    if (last == null) return DateTime(start.year, start.month, start.day);
    switch (period) {
      case daily:
        return DateTime(last.year, last.month, last.day + 1);
      case weekly:
        return DateTime(last.year, last.month, last.day + 7);
      case yearly:
        return _clampDay(last.year + 1, start.month, start.day);
      case everyDays:
        final n = (every ?? 1).clamp(1, 3650);
        return DateTime(last.year, last.month, last.day + n);
      default:
        final m = DateTime(last.year, last.month + 1, 1);
        return _clampDay(m.year, m.month, start.day);
    }
  }

  static DateTime _clampDay(int y, int m, int d) {
    final lastDay = DateTime(y, m + 1, 0).day;
    return DateTime(y, m, d > lastDay ? lastDay : d);
  }
}

String _dayKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _expenseActor(String? actorName) {
  final a = (actorName ?? '').trim();
  return a.isEmpty ? 'غير معروف' : a;
}

/// `prefix` فارغًا لجدول [expenses] بدون اسم مستعار، أو `e.` ضمن JOIN.
void _appendExpenseLedgerStatusFilter(
  List<String> where,
  List<Object?> args,
  String? status, {
  String prefix = '',
}) {
  final raw = (status ?? '').trim().toLowerCase();
  if (raw.isEmpty || raw == 'all') return;
  if (raw == 'recurring') {
    where.add('${prefix}isRecurring = ?');
    args.add(1);
    return;
  }
  where.add('${prefix}status = ?');
  args.add(raw);
}

extension DbExpenses on DatabaseHelper {
  /// يضمن وجود [global_id] للفئة ويُرجعه للمزامنة السحابية (لا يُعتمد على categoryId المحلي بين الأجهزة).
  Future<String> _ensureCategoryGlobalId(
    DatabaseExecutor txn,
    int categoryId,
  ) async {
    final rows = await txn.query(
      'expense_categories',
      columns: ['global_id'],
      where: 'id = ?',
      whereArgs: [categoryId],
      limit: 1,
    );
    var gid = rows.isEmpty
        ? ''
        : (rows.first['global_id'] as String?)?.trim() ?? '';
    if (gid.isEmpty) {
      gid = const Uuid().v4();
      await txn.update(
        'expense_categories',
        {'global_id': gid},
        where: 'id = ?',
        whereArgs: [categoryId],
      );
    }
    return gid;
  }

  Future<List<Map<String, dynamic>>> getExpenseCategories({int tenantId = 1}) async {
    final db = await database;
    await ensureExpensesSchema(db);
    return db.query(
      'expense_categories',
      where: 'tenantId = ? AND isActive = 1',
      whereArgs: [tenantId],
      orderBy: 'sortOrder ASC, id ASC',
    );
  }

  /// شروط الفلترة المشتركة لكل قراءات شاشة المصروفات.
  ///
  /// المحذوف حذفاً ناعماً لا يظهر أبداً. [status]: `all` | `paid` | `pending`
  /// | `recurring`. المجاميع تمرّر `paid` بدل `all` فلا يدخل المستحق في الأرقام.
  ({List<String> where, List<Object?> args}) _expenseFilter({
    required DateTime from,
    required DateTime to,
    required int tenantId,
    int? categoryId,
    String? status,
    String? query,
    String? paySource,
  }) {
    final fromIso = DateTime(from.year, from.month, from.day).toIso8601String();
    final toIso =
        DateTime(to.year, to.month, to.day, 23, 59, 59).toIso8601String();
    final where = <String>[
      'e.tenantId = ?',
      'e.deleted_at IS NULL',
      'e.occurredAt BETWEEN ? AND ?',
    ];
    final args = <Object?>[tenantId, fromIso, toIso];
    if (categoryId != null) {
      where.add('e.categoryId = ?');
      args.add(categoryId);
    }
    _appendExpenseLedgerStatusFilter(where, args, status, prefix: 'e.');
    if (paySource != null && paySource.isNotEmpty) {
      // الصفوف القديمة بلا مصدر: الصندوق إن مسّته، وإلا «من الخارج».
      where.add(
        "COALESCE(NULLIF(e.paymentSource, ''), "
        "CASE WHEN e.affectsCash = 1 THEN 'cash' ELSE 'outside' END) = ?",
      );
      args.add(paySource);
    }
    final q = (query ?? '').trim();
    if (q.isNotEmpty) {
      where.add(
        '(e.description LIKE ? OR c.name LIKE ? '
        'OR IFNULL(e.invoiceRef, "") LIKE ? '
        'OR IFNULL(e.landlordOrProperty, "") LIKE ? '
        'OR IFNULL(e.taxKind, "") LIKE ?)',
      );
      final like = '%$q%';
      args.addAll([like, like, like, like, like]);
    }
    return (where: where, args: args);
  }

  Future<List<Map<String, dynamic>>> getExpenses({
    required DateTime from,
    required DateTime to,
    int? categoryId,
    String? status,
    String? query,
    int limit = 500,
    String? paySource,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await _ensureSupplierApTables(db);
    final f = _expenseFilter(
      from: from,
      to: to,
      tenantId: tenantId,
      categoryId: categoryId,
      status: status,
      query: query,
      paySource: paySource,
    );
    return db.rawQuery('''
      SELECT 
        e.*,
        c.name AS categoryName,
        c.kind AS categoryKind,
        u.displayName AS employeeDisplayName,
        u.username AS employeeUsername,
        sp.name AS supplierName
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      LEFT JOIN users u ON u.id = e.employeeUserId
      LEFT JOIN suppliers sp ON sp.id = e.supplierId
      WHERE ${f.where.join(' AND ')}
      ORDER BY e.occurredAt DESC, e.id DESC
      LIMIT ?
    ''', [...f.args, limit]);
  }

  /// مصروف واحد برقمه مع اسم الفئة والموظف (لطباعة سنده بعد الحفظ).
  Future<Map<String, dynamic>?> getExpenseJoinedById(
    int id, {
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await _ensureSupplierApTables(db);
    final rows = await db.rawQuery('''
      SELECT 
        e.*,
        c.name AS categoryName,
        c.kind AS categoryKind,
        u.displayName AS employeeDisplayName,
        u.username AS employeeUsername,
        sp.name AS supplierName
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      LEFT JOIN users u ON u.id = e.employeeUserId
      LEFT JOIN suppliers sp ON sp.id = e.supplierId
      WHERE e.id = ? AND e.tenantId = ?
      LIMIT 1
    ''', [id, tenantId]);
    return rows.isEmpty ? null : rows.first;
  }

  Future<double> sumExpensesFiltered({
    required DateTime from,
    required DateTime to,
    int? categoryId,
    String? status,
    String? query,
    String? paySource,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final f = _expenseFilter(
      from: from,
      to: to,
      tenantId: tenantId,
      categoryId: categoryId,
      status: status,
      query: query,
      paySource: paySource,
    );
    final rows = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(e.amount), 0) AS s
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      WHERE ${f.where.join(' AND ')}
      ''',
      f.args,
    );
    return (rows.first['s'] as num?)?.toDouble() ?? 0.0;
  }

  /// عدد المصروفات بنفس فلاتر القائمة (لا يتقيد بحد التحميل 500).
  Future<int> countExpensesFiltered({
    required DateTime from,
    required DateTime to,
    int? categoryId,
    String? status,
    String? query,
    String? paySource,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final f = _expenseFilter(
      from: from,
      to: to,
      tenantId: tenantId,
      categoryId: categoryId,
      status: status,
      query: query,
      paySource: paySource,
    );
    final rows = await db.rawQuery(
      '''
      SELECT COUNT(*) AS n
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      WHERE ${f.where.join(' AND ')}
      ''',
      f.args,
    );
    return (rows.first['n'] as num?)?.toInt() ?? 0;
  }

  /// أرقام ثابتة لا تتأثر بفلاتر الشاشة: مدفوع اليوم، مدفوع هذا الشهر،
  /// والمستحقات غير المدفوعة كلها (مجموعها وعددها).
  Future<({double todayPaid, double monthPaid, double pendingTotal, int pendingCount})>
      expenseQuickTotals({DateTime? now, int tenantId = 1}) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final n = now ?? DateTime.now();
    final dayStart = DateTime(n.year, n.month, n.day).toIso8601String();
    final dayEnd =
        DateTime(n.year, n.month, n.day, 23, 59, 59).toIso8601String();
    final monthStart = DateTime(n.year, n.month, 1).toIso8601String();
    final rows = await db.rawQuery(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN status = 'paid'
          AND occurredAt BETWEEN ? AND ? THEN amount END), 0) AS today_paid,
        COALESCE(SUM(CASE WHEN status = 'paid'
          AND occurredAt BETWEEN ? AND ? THEN amount END), 0) AS month_paid,
        COALESCE(SUM(CASE WHEN status = 'pending' THEN amount END), 0) AS pending_total,
        COALESCE(SUM(CASE WHEN status = 'pending' THEN 1 ELSE 0 END), 0) AS pending_count
      FROM expenses
      WHERE tenantId = ? AND deleted_at IS NULL
      ''',
      [dayStart, dayEnd, monthStart, dayEnd, tenantId],
    );
    final r = rows.first;
    return (
      todayPaid: (r['today_paid'] as num?)?.toDouble() ?? 0.0,
      monthPaid: (r['month_paid'] as num?)?.toDouble() ?? 0.0,
      pendingTotal: (r['pending_total'] as num?)?.toDouble() ?? 0.0,
      pendingCount: (r['pending_count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<int> insertExpense({
    required int categoryId,
    required double amount,
    required DateTime occurredAt,
    required String status,
    String? description,
    int? employeeUserId,
    bool isRecurring = false,
    int? recurringDay,
    int? recurringOriginId,
    String? attachmentPath,
    bool affectsCash = true,
    int tenantId = 1,
    String? invoiceRef,
    String? landlordOrProperty,
    String? taxKind,
    String? actorName,
    String? globalId,
    Map<String, Object?>? extra,
    String? purchaseCostGid,
    double capitalizedAmount = 0,
    DatabaseExecutor? inTxn,
  }) async {
    final db = await database;
    // داخل معاملة مفتوحة لا نلمس [db] (ينتظر القفل). المستدعي يضمن الجداول.
    if (inTxn == null) {
      await ensureExpensesSchema(db);
      await ensureCashLedgerGlobalIdSchema(db);
    }
    final nowIso = DateTime.now().toUtc().toIso8601String();
    late int expenseId;
    final fixedGlobalId = globalId;
    Future<void> run(Future<void> Function(DatabaseExecutor txn) body) =>
        inTxn != null ? body(inTxn) : db.transaction(body);
    await run((txn) async {
      final globalId = fixedGlobalId ?? const Uuid().v4();
      final categoryGlobalId = await _ensureCategoryGlobalId(txn, categoryId);
      final basePayload = {
        'global_id': globalId,
        'tenantId': tenantId,
        'categoryId': categoryId,
        'category_global_id': categoryGlobalId,
        'amount': amount,
        'occurredAt': occurredAt.toIso8601String(),
        'status': status,
        'description': description,
        'employeeUserId': employeeUserId,
        'isRecurring': isRecurring ? 1 : 0,
        'recurringDay': recurringDay,
        'recurringOriginId': recurringOriginId,
        'attachmentPath': attachmentPath,
        'affectsCash': affectsCash ? 1 : 0,
        'invoiceRef': invoiceRef,
        'landlordOrProperty': landlordOrProperty,
        'taxKind': taxKind,
        'paymentSource':
            affectsCash ? ExpensePaySource.cash : ExpensePaySource.outside,
        'paidAt': status == 'paid' ? occurredAt.toIso8601String() : null,
        'dueDate': status == 'pending' ? _dayKey(occurredAt) : null,
        'createdByName': actorName?.trim().isEmpty == true ? null : actorName?.trim(),
        if (purchaseCostGid != null) 'purchase_cost_gid': purchaseCostGid,
        if (capitalizedAmount != 0) 'capitalized_amount': capitalizedAmount,
        'createdAt': nowIso,
        'updatedAt': nowIso,
        ...?extra,
      };
      expenseId = await txn.insert('expenses', basePayload);

      final actor = _expenseActor(actorName);
      final statusLabel = status == 'paid' ? 'مدفوع' : 'معلق';
      await _insertActivityLogInTxn(
        txn,
        type: 'expense_created',
        refTable: 'expenses',
        refId: expenseId,
        title: 'تسجيل مصروف',
        details: 'الفئة #$categoryId • الحالة: $statusLabel • المنفذ: $actor'
            '${employeeUserId != null ? ' • المستفيد: الموظف #$employeeUserId' : ''}',
        amount: amount,
        tenantId: tenantId,
      );
      int? ledgerId;
      String? ledgerNote;
      int? openShiftIdForRpc;
      if (affectsCash && status == 'paid') {
        final link = await _linkExpenseToCashLedger(
          txn,
          expenseGlobalId: globalId,
          expenseId: expenseId,
          categoryId: categoryId,
          amount: amount,
          description: description,
          occurredAt: occurredAt,
          tenantId: tenantId,
          actorName: actor,
        );
        ledgerId = link.ledgerId;
        ledgerNote = link.note;
        openShiftIdForRpc = link.workShiftId;
        await txn.update(
          'expenses',
          {'cashLedgerId': ledgerId},
          where: 'id = ?',
          whereArgs: [expenseId],
        );
      }

      final queuePayload = Map<String, dynamic>.from(basePayload)
        ..['cashLedgerId'] = ledgerId;
      if (affectsCash && status == 'paid' && ledgerNote != null) {
        queuePayload['cash_ledger_entry'] = _cashLedgerEntryForExpenseRpc(
          expenseGlobalId: globalId,
          tenantId: tenantId,
          amount: amount,
          descriptionLine: ledgerNote,
          occurredAt: occurredAt,
          workShiftId: openShiftIdForRpc,
          updatedAtIso: nowIso,
        );
      } else {
        queuePayload['cash_ledger_entry'] = null;
      }

      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'expense',
        globalId: globalId,
        operation: 'INSERT',
        payload: queuePayload,
      );
    });
    CloudSyncService.instance.scheduleSyncSoon();
    if (extra?['paymentSource'] == ExpensePaySource.supplier) {
      await syncExpenseSupplierBill(
          id: expenseId, tenantId: tenantId, actorName: actorName);
    }
    return expenseId;
  }

  Future<({int ledgerId, String note, int? workShiftId})> _linkExpenseToCashLedger(
    DatabaseExecutor txn, {
    required String expenseGlobalId,
    required int expenseId,
    required int categoryId,
    required double amount,
    String? description,
    required DateTime occurredAt,
    int tenantId = 1,
    String? actorName,
  }) async {
    int? openShiftId;
    final ws = await txn.query(
      'work_shifts',
      columns: ['id'],
      where: 'closedAt IS NULL',
      limit: 1,
    );
    if (ws.isNotEmpty) openShiftId = ws.first['id'] as int?;

    final catRows = await txn.query(
      'expense_categories',
      columns: ['name'],
      where: 'id = ?',
      whereArgs: [categoryId],
      limit: 1,
    );
    final catName = catRows.isNotEmpty
        ? (catRows.first['name']?.toString() ?? 'مصروف')
        : 'مصروف';
    final extra = (description != null && description.isNotEmpty) ? ' — $description' : '';
    final note = 'مصروف — $catName$extra (#exp:$expenseId)';
    final ledgerGlobalId = _expenseCashLedgerGlobalId(expenseGlobalId);
    final updatedIso = DateTime.now().toUtc().toIso8601String();
    final fils = -(amount.abs() * 1000).round();
    final row = <String, dynamic>{
      'global_id': ledgerGlobalId,
      'tenantId': tenantId,
      'transactionType': 'expense_out',
      'amount': -amount.abs(),
      'amountFils': fils,
      'description': note,
      'invoiceId': null,
      'workShiftId': openShiftId,
      'createdAt': occurredAt.toIso8601String(),
      'updatedAt': updatedIso,
    };

    final existing = await txn.query(
      'cash_ledger',
      columns: ['id'],
      where: 'global_id = ?',
      whereArgs: [ledgerGlobalId],
      limit: 1,
    );

    late final int id;
    if (existing.isEmpty) {
      id = await txn.insert('cash_ledger', row);
    } else {
      id = existing.first['id'] as int;
      await txn.update('cash_ledger', row, where: 'id = ?', whereArgs: [id]);
    }

    final actor = (actorName ?? '').trim().isEmpty ? 'غير معروف' : actorName!.trim();
    if (existing.isEmpty) {
      await _insertActivityLogInTxn(
        txn,
        type: 'cash_entry_created',
        refTable: 'cash_ledger',
        refId: id,
        title: 'قيد صندوق: مصروف',
        details: 'مصروف #$expenseId • فئة #$categoryId • المنفذ: $actor',
        amount: -amount.abs(),
        tenantId: tenantId,
      );
    }
    return (ledgerId: id, note: note, workShiftId: openShiftId);
  }

  Future<void> updateExpense({
    required int id,
    required int categoryId,
    required double amount,
    required DateTime occurredAt,
    required String status,
    String? description,
    int? employeeUserId,
    bool isRecurring = false,
    int? recurringDay,
    String? attachmentPath,
    bool affectsCash = true,
    int tenantId = 1,
    String? invoiceRef,
    String? landlordOrProperty,
    String? taxKind,
    String? actorName,
    Map<String, Object?>? extra,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await ensureCashLedgerGlobalIdSchema(db);
    await db.transaction((txn) async {
      final existingRows = await txn.query(
        'expenses',
        columns: ['global_id', 'createdAt', 'cashLedgerId'],
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
        limit: 1,
      );
      if (existingRows.isEmpty) return;

      String globalId = existingRows.first['global_id'] as String? ?? '';
      if (globalId.isEmpty) {
        globalId = const Uuid().v4();
      }
      final createdAt =
          existingRows.first['createdAt'] as String? ??
          DateTime.now().toUtc().toIso8601String();
      final priorLedger = (existingRows.first['cashLedgerId'] as num?)?.toInt();
      final actor = _expenseActor(actorName);
      final ledgerGid = _expenseCashLedgerGlobalId(globalId);

      int? newLedgerId;
      ({int ledgerId, String note, int? workShiftId})? paidLink;
      if (affectsCash && status == 'paid') {
        paidLink = await _linkExpenseToCashLedger(
          txn,
          expenseGlobalId: globalId,
          expenseId: id,
          categoryId: categoryId,
          amount: amount,
          description: description,
          occurredAt: occurredAt,
          tenantId: tenantId,
          actorName: actor,
        );
        newLedgerId = paidLink.ledgerId;
      } else {
        final removed = await txn.delete(
          'cash_ledger',
          where: 'global_id = ?',
          whereArgs: [ledgerGid],
        );
        if (removed > 0 && priorLedger != null) {
          await _insertActivityLogInTxn(
            txn,
            type: 'cash_entry_deleted',
            refTable: 'cash_ledger',
            refId: priorLedger,
            title: 'حذف قيد صندوق: مصروف',
            details: 'تم حذف القيد المرتبط بمصروف #$id أثناء التعديل • المنفذ: $actor',
            amount: null,
            tenantId: tenantId,
          );
        }
      }

      final nowIso = DateTime.now().toUtc().toIso8601String();
      final categoryGlobalId = await _ensureCategoryGlobalId(txn, categoryId);

      final Map<String, dynamic>? cashLedgerRpc = paidLink != null
          ? _cashLedgerEntryForExpenseRpc(
              expenseGlobalId: globalId,
              tenantId: tenantId,
              amount: amount,
              descriptionLine: paidLink.note,
              occurredAt: occurredAt,
              workShiftId: paidLink.workShiftId,
              updatedAtIso: nowIso,
            )
          : null;

      final payload = {
        'global_id': globalId,
        'tenantId': tenantId,
        'categoryId': categoryId,
        'category_global_id': categoryGlobalId,
        'amount': amount,
        'occurredAt': occurredAt.toIso8601String(),
        'status': status,
        'description': description,
        'employeeUserId': employeeUserId,
        'isRecurring': isRecurring ? 1 : 0,
        'recurringDay': recurringDay,
        'attachmentPath': attachmentPath,
        'invoiceRef': invoiceRef,
        'landlordOrProperty': landlordOrProperty,
        'taxKind': taxKind,
        'affectsCash': affectsCash ? 1 : 0,
        'cashLedgerId': newLedgerId,
        'createdAt': createdAt,
        'updatedAt': nowIso,
        if (status == 'pending') 'paidAt': null,
        ...?extra,
      };

      await txn.update(
        'expenses',
        payload,
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
      );

      final queuePayload = Map<String, dynamic>.from(payload)
        ..['cash_ledger_entry'] = cashLedgerRpc;
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'expense',
        globalId: globalId,
        operation: 'UPDATE',
        payload: queuePayload,
      );
      final statusLabel = status == 'paid' ? 'مدفوع' : 'معلق';
      await _insertActivityLogInTxn(
        txn,
        type: 'expense_updated',
        refTable: 'expenses',
        refId: id,
        title: 'تعديل مصروف',
        details: 'الفئة #$categoryId • الحالة: $statusLabel • المنفذ: $actor',
        amount: amount,
        tenantId: tenantId,
      );
    });
    CloudSyncService.instance.scheduleSyncSoon();
    await syncExpenseSupplierBill(id: id, tenantId: tenantId, actorName: actorName);
  }

  /// حذف ناعم: يبقى المصروف في القاعدة بعلامة `deleted_at` ويُسجَّل من حذفه
  /// في سجل النشاط، ويُحذف قيد الصندوق المرتبط فيعود المبلغ للصندوق.
  Future<void> deleteExpense({
    required int id,
    int tenantId = 1,
    String? actorName,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await ensureCashLedgerGlobalIdSchema(db);
    await db.transaction((txn) async {
      final prior = await txn.query(
        'expenses',
        columns: ['cashLedgerId', 'categoryId', 'amount', 'employeeUserId', 'global_id'],
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
        limit: 1,
      );
      final actor = _expenseActor(actorName);
      final priorLedger = prior.isNotEmpty
          ? (prior.first['cashLedgerId'] as num?)?.toInt()
          : null;
      final priorGid =
          prior.isNotEmpty ? (prior.first['global_id'] as String? ?? '') : '';
      var removedLedger = 0;
      if (priorLedger != null) {
        removedLedger += await txn
            .delete('cash_ledger', where: 'id = ?', whereArgs: [priorLedger]);
      }
      if (priorGid.isNotEmpty) {
        removedLedger += await txn.delete(
          'cash_ledger',
          where: 'global_id = ?',
          whereArgs: [_expenseCashLedgerGlobalId(priorGid)],
        );
      }
      if (removedLedger > 0) {
        await _insertActivityLogInTxn(
          txn,
          type: 'cash_entry_deleted',
          refTable: 'cash_ledger',
          refId: priorLedger ?? id,
          title: 'حذف قيد صندوق: مصروف',
          details: 'حذف المصروف #$id أدى لحذف القيد المرتبط • المنفذ: $actor',
          amount: null,
          tenantId: tenantId,
        );
      }
      final globalId = prior.isNotEmpty ? (prior.first['global_id'] as String? ?? '') : '';

      final deleteSyncIso = DateTime.now().toUtc().toIso8601String();
      await txn.update(
        'expenses',
        {
          'deleted_at': deleteSyncIso,
          'updatedAt': deleteSyncIso,
          'cashLedgerId': null,
        },
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
      );

      if (globalId.isNotEmpty) {
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'expense',
          globalId: globalId,
          operation: 'DELETE',
          payload: {
            'global_id': globalId,
            'updatedAt': deleteSyncIso,
          },
        );
      }
      final categoryId = prior.isNotEmpty
          ? (prior.first['categoryId'] as num?)?.toInt()
          : null;
      final amount = prior.isNotEmpty
          ? (prior.first['amount'] as num?)?.toDouble()
          : null;
      await _insertActivityLogInTxn(
        txn,
        type: 'expense_deleted',
        refTable: 'expenses',
        refId: id,
        title: 'حذف مصروف',
        details: 'الفئة #${categoryId ?? '-'} • المنفذ: $actor',
        amount: amount,
        tenantId: tenantId,
      );
    });
    CloudSyncService.instance.scheduleSyncSoon();
    await syncExpenseSupplierBill(id: id, tenantId: tenantId, actorName: actorName);
  }

  /// تسجيل دفع مصروف مستحق: يصبح مدفوعاً بتاريخ الدفع ومن المصدر المختار.
  /// من الصندوق يكتب قيد الصندوق، وعلى حساب مورد يضيف فاتورة على المورد.
  /// لا يغيّر شيئاً في مصروف مدفوع أصلاً أو محذوف.
  Future<bool> markExpensePaid({
    required int id,
    DateTime? paidAt,
    String? paySource,
    int? supplierId,
    int tenantId = 1,
    String? actorName,
  }) async {
    final row = await getExpenseJoinedById(id, tenantId: tenantId);
    if (row == null || row['deleted_at'] != null) return false;
    if ((row['status'] ?? 'paid').toString() == 'paid') return false;
    String? txt(String k) {
      final v = (row[k] ?? '').toString().trim();
      return v.isEmpty ? null : v;
    }

    final source = paySource ??
        txt('paymentSource') ??
        ((((row['affectsCash'] as num?)?.toInt() ?? 1) == 1)
            ? ExpensePaySource.cash
            : ExpensePaySource.outside);
    final when = paidAt ?? DateTime.now();
    final supplier =
        source == ExpensePaySource.supplier
            ? (supplierId ?? (row['supplierId'] as num?)?.toInt())
            : null;
    if (source == ExpensePaySource.supplier && supplier == null) return false;

    await updateExpense(
      id: id,
      categoryId: (row['categoryId'] as num).toInt(),
      amount: (row['amount'] as num).toDouble(),
      occurredAt: when,
      status: 'paid',
      description: txt('description'),
      employeeUserId: (row['employeeUserId'] as num?)?.toInt(),
      isRecurring: ((row['isRecurring'] as num?)?.toInt() ?? 0) == 1,
      recurringDay: (row['recurringDay'] as num?)?.toInt(),
      attachmentPath: txt('attachmentPath'),
      affectsCash: ExpensePaySource.affectsCash(source),
      tenantId: tenantId,
      invoiceRef: txt('invoiceRef'),
      landlordOrProperty: txt('landlordOrProperty'),
      taxKind: txt('taxKind'),
      actorName: actorName,
      extra: {
        'paymentSource': source,
        'paidAt': when.toIso8601String(),
        'supplierId': supplier,
      },
    );
    return true;
  }

  /// مصروف مدفوع «على حساب مورد» يضيف فاتورة بمبلغه على المورد مرة واحدة.
  /// مصروف لم يعد كذلك (عُدّل أو حُذف أو صار مستحقاً) تُحذف فاتورته.
  Future<void> syncExpenseSupplierBill({
    required int id,
    int tenantId = 1,
    String? actorName,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    // أغلب المصروفات من الصندوق: لا عمل ولا فحص جداول.
    final quick = await db.query(
      'expenses',
      columns: ['paymentSource', 'supplier_bill_global_id'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (quick.isEmpty) return;
    if (quick.first['paymentSource'] != ExpensePaySource.supplier &&
        (quick.first['supplier_bill_global_id'] ?? '').toString().isEmpty) {
      return;
    }
    await _ensureSupplierApTables(db);
    await ensureFinancialGlobalIdSchema(db);
    final rows = await db.rawQuery(
      'SELECT e.*, c.name AS categoryName FROM expenses e '
      'LEFT JOIN expense_categories c ON c.id = e.categoryId '
      'WHERE e.id = ? AND e.tenantId = ? LIMIT 1',
      [id, tenantId],
    );
    if (rows.isEmpty) return;
    final r = rows.first;
    final billGid = (r['supplier_bill_global_id'] ?? '').toString().trim();
    final supplierId = (r['supplierId'] as num?)?.toInt();
    final amount = (r['amount'] as num?)?.toDouble() ?? 0;
    final wants = r['deleted_at'] == null &&
        r['status'] == 'paid' &&
        r['paymentSource'] == ExpensePaySource.supplier &&
        supplierId != null &&
        amount > 0;

    Future<Map<String, Object?>?> bill() async {
      if (billGid.isEmpty) return null;
      final b = await db.query(
        'supplier_bills',
        where: 'global_id = ?',
        whereArgs: [billGid],
        limit: 1,
      );
      return b.isEmpty ? null : b.first;
    }

    final current = await bill();
    if (!wants) {
      if (current != null) {
        await db.delete('supplier_bills', where: 'global_id = ?', whereArgs: [billGid]);
        await db.update(
          'expenses',
          {'supplier_bill_global_id': null},
          where: 'id = ?',
          whereArgs: [id],
        );
        CloudSyncService.instance.scheduleSyncSoon();
      }
      return;
    }
    final note = 'مصروف: ${r['categoryName'] ?? ''}'
        '${(r['description'] ?? '').toString().trim().isEmpty ? '' : ' — ${r['description']}'}'
        ' (#exp:$id)';
    if (current != null &&
        (current['supplierId'] as num?)?.toInt() == supplierId) {
      if (((current['amount'] as num?)?.toDouble() ?? 0) != amount) {
        await db.update(
          'supplier_bills',
          {
            'amount': amount,
            'note': note,
            'updatedAt': DateTime.now().toUtc().toIso8601String(),
          },
          where: 'global_id = ?',
          whereArgs: [billGid],
        );
        CloudSyncService.instance.scheduleSyncSoon();
      }
      return;
    }
    if (current != null) {
      await db.delete('supplier_bills', where: 'global_id = ?', whereArgs: [billGid]);
    }
    final newId = await insertSupplierBill(
      supplierId: supplierId,
      amount: amount,
      note: note,
      theirBillDate: DateTime.tryParse((r['occurredAt'] ?? '').toString()),
      theirReference: (r['invoiceRef'] ?? '').toString().trim().isEmpty
          ? null
          : r['invoiceRef'].toString(),
      createdByUserName: actorName,
    );
    final nb = await db.query(
      'supplier_bills',
      columns: ['global_id'],
      where: 'id = ?',
      whereArgs: [newId],
      limit: 1,
    );
    await db.update(
      'expenses',
      {'supplier_bill_global_id': nb.isEmpty ? null : nb.first['global_id']},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ── المتكررات (expense_schedules) ─────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getExpenseSchedules({
    int tenantId = 1,
    bool includeStopped = true,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    return db.rawQuery(
      '''
      SELECT s.*, c.name AS categoryName, c.kind AS categoryKind,
        u.displayName AS employeeDisplayName
      FROM expense_schedules s
      LEFT JOIN expense_categories c ON c.id = s.categoryId
      LEFT JOIN users u ON u.id = s.employeeUserId
      WHERE s.tenantId = ? AND s.deleted_at IS NULL
        ${includeStopped ? '' : 'AND s.isActive = 1'}
      ORDER BY s.isActive DESC, s.startDate ASC, s.id ASC
      ''',
      [tenantId],
    );
  }

  /// يحفظ متكرراً جديداً أو يعدّله. [lastDueDate] لمتكرر أُنشئ مع أول دفعة له.
  Future<String> saveExpenseSchedule({
    String? globalId,
    required int categoryId,
    required double amount,
    String? description,
    required String period,
    int? everyDays,
    required DateTime startDate,
    DateTime? endDate,
    bool isActive = true,
    String paymentSource = ExpensePaySource.cash,
    int? supplierId,
    int? employeeUserId,
    String? salaryKind,
    String? invoiceRef,
    String? landlordOrProperty,
    DateTime? lastDueDate,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final gid = globalId ?? const Uuid().v4();
    final catGid = await _ensureCategoryGlobalId(db, categoryId);
    final values = <String, Object?>{
      'global_id': gid,
      'tenantId': tenantId,
      'categoryId': categoryId,
      'category_global_id': catGid,
      'amount': amount,
      'description': description,
      'period': period,
      'everyDays': everyDays,
      'startDate': _dayKey(startDate),
      'endDate': endDate == null ? null : _dayKey(endDate),
      'isActive': isActive ? 1 : 0,
      'paymentSource': paymentSource,
      'supplierId': supplierId,
      'employeeUserId': employeeUserId,
      'salaryKind': salaryKind,
      'invoiceRef': invoiceRef,
      'landlordOrProperty': landlordOrProperty,
      'updatedAt': nowIso,
    };
    final existing = await db.query(
      'expense_schedules',
      columns: ['id'],
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );
    if (existing.isEmpty) {
      values['createdAt'] = nowIso;
      values['lastDueDate'] = lastDueDate == null ? null : _dayKey(lastDueDate);
      await db.insert('expense_schedules', values);
    } else {
      if (lastDueDate != null) values['lastDueDate'] = _dayKey(lastDueDate);
      await db.update(
        'expense_schedules',
        values,
        where: 'global_id = ?',
        whereArgs: [gid],
      );
    }
    CloudSyncService.instance.scheduleSyncSoon();
    return gid;
  }

  Future<void> setExpenseScheduleActive(String globalId, bool active) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await db.update(
      'expense_schedules',
      {
        'isActive': active ? 1 : 0,
        'updatedAt': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'global_id = ?',
      whereArgs: [globalId],
    );
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// حذف المتكرر يوقف توليده؛ المستحقات التي ولّدها تبقى كما هي.
  Future<void> deleteExpenseSchedule(String globalId) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final now = DateTime.now().toUtc().toIso8601String();
    await db.update(
      'expense_schedules',
      {'deleted_at': now, 'updatedAt': now, 'isActive': 0},
      where: 'global_id = ?',
      whereArgs: [globalId],
    );
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// المتكررات القديمة (مصروف بعلامة isRecurring) تصير جداول شهرية مرة
  /// واحدة. المعرّف ثابت من معرّف المصروف فلا يتكرر إن رحّل جهازان معاً.
  Future<void> _migrateLegacyRecurringTemplates(int tenantId) async {
    final db = await database;
    final templates = await db.rawQuery(
      '''
      SELECT e.* FROM expenses e
      WHERE e.tenantId = ? AND e.deleted_at IS NULL
        AND e.isRecurring = 1 AND e.recurringOriginId IS NULL
      ''',
      [tenantId],
    );
    for (final t in templates) {
      final id = (t['id'] as num).toInt();
      var tGid = (t['global_id'] ?? '').toString().trim();
      if (tGid.isEmpty) {
        tGid = const Uuid().v4();
        await db.update('expenses', {'global_id': tGid},
            where: 'id = ?', whereArgs: [id]);
      }
      final schedGid = 'sch_$tGid';
      final occurred =
          DateTime.tryParse((t['occurredAt'] ?? '').toString()) ?? DateTime.now();
      final day = ((t['recurringDay'] as num?)?.toInt() ?? occurred.day).clamp(1, 28);
      var last = DateTime(occurred.year, occurred.month, day);
      // نسخ ولّدها النظام القديم: آخرها يحدد آخر شهر مُستحق.
      final copies = await db.rawQuery(
        'SELECT MAX(createdAt) AS m FROM expenses WHERE recurringOriginId = ?',
        [id],
      );
      final lastCopy = DateTime.tryParse((copies.first['m'] ?? '').toString());
      if (lastCopy != null) {
        final lc = lastCopy.toLocal();
        final cand = DateTime(lc.year, lc.month, day);
        if (cand.isAfter(last)) last = cand;
      }
      final exists = await db.query('expense_schedules',
          columns: ['id'], where: 'global_id = ?', whereArgs: [schedGid], limit: 1);
      if (exists.isEmpty) {
        final catId = (t['categoryId'] as num).toInt();
        final affects = ((t['affectsCash'] as num?)?.toInt() ?? 1) == 1;
        await saveExpenseSchedule(
          globalId: schedGid,
          categoryId: catId,
          amount: (t['amount'] as num).toDouble(),
          description: (t['description'] as String?)?.trim(),
          period: ExpensePeriod.monthly,
          startDate: DateTime(occurred.year, occurred.month, day),
          paymentSource: (t['paymentSource'] as String?) ??
              (affects ? ExpensePaySource.cash : ExpensePaySource.outside),
          employeeUserId: (t['employeeUserId'] as num?)?.toInt(),
          invoiceRef: (t['invoiceRef'] as String?)?.trim(),
          landlordOrProperty: (t['landlordOrProperty'] as String?)?.trim(),
          lastDueDate: last,
          tenantId: tenantId,
        );
        await db.update('expense_schedules', {'originExpenseId': id},
            where: 'global_id = ?', whereArgs: [schedGid]);
      }
      await db.update(
        'expenses',
        {
          'isRecurring': 0,
          'schedule_global_id': schedGid,
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    }
  }

  /// يولّد المستحقات من المتكررات حتى اليوم. كل موعد يُنشأ «غير مدفوع» ولا
  /// يمس الصندوق؛ الدفع بـ[markExpensePaid]. معرّف المستحق ثابت (المتكرر +
  /// التاريخ)، فلا يتكرر بين الأجهزة ولا يعود ما حذفه المستخدم. يلحق 12 موعداً
  /// فائتاً على الأكثر لكل متكرر.
  Future<int> generateDueRecurringExpenses({
    DateTime? asOf,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await _migrateLegacyRecurringTemplates(tenantId);
    final now = asOf ?? DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final schedules = await db.query(
      'expense_schedules',
      where: 'tenantId = ? AND deleted_at IS NULL AND isActive = 1',
      whereArgs: [tenantId],
    );
    var created = 0;
    for (final s in schedules) {
      final gid = (s['global_id'] ?? '').toString();
      if (gid.isEmpty) continue;
      final start = DateTime.tryParse((s['startDate'] ?? '').toString());
      if (start == null) continue;
      final end = DateTime.tryParse((s['endDate'] ?? '').toString());
      final period = (s['period'] ?? ExpensePeriod.monthly).toString();
      final every = (s['everyDays'] as num?)?.toInt();
      var last = DateTime.tryParse((s['lastDueDate'] ?? '').toString());
      var catId = (s['categoryId'] as num?)?.toInt();
      final catGid = (s['category_global_id'] ?? '').toString();
      if (catGid.isNotEmpty) {
        final c = await db.query('expense_categories',
            columns: ['id'], where: 'global_id = ?', whereArgs: [catGid], limit: 1);
        if (c.isNotEmpty) catId = (c.first['id'] as num).toInt();
      }
      if (catId == null) continue;
      final source = (s['paymentSource'] ?? ExpensePaySource.cash).toString();
      for (var i = 0; i < 12; i++) {
        final due = ExpensePeriod.next(period, start, last, every: every);
        if (due.isAfter(today)) break;
        if (end != null && due.isAfter(end)) break;
        final occGid = '${gid}_${_dayKey(due)}';
        final dup = await db.query('expenses',
            columns: ['id'], where: 'global_id = ?', whereArgs: [occGid], limit: 1);
        if (dup.isEmpty) {
          await insertExpense(
            globalId: occGid,
            tenantId: tenantId,
            categoryId: catId,
            amount: (s['amount'] as num).toDouble(),
            occurredAt: due,
            status: 'pending',
            description: (s['description'] as String?),
            employeeUserId: (s['employeeUserId'] as num?)?.toInt(),
            recurringOriginId: (s['originExpenseId'] as num?)?.toInt(),
            affectsCash: ExpensePaySource.affectsCash(source),
            invoiceRef: (s['invoiceRef'] as String?)?.trim(),
            landlordOrProperty: (s['landlordOrProperty'] as String?)?.trim(),
            actorName: 'تلقائي (مصروف متكرر)',
            extra: {
              'schedule_global_id': gid,
              'dueDate': _dayKey(due),
              'paymentSource': source,
              'supplierId': (s['supplierId'] as num?)?.toInt(),
              'salaryKind': s['salaryKind'],
            },
          );
          created++;
        }
        last = due;
      }
      if (last != null &&
          _dayKey(last) != (s['lastDueDate'] ?? '').toString()) {
        await db.update(
          'expense_schedules',
          {'lastDueDate': _dayKey(last)},
          where: 'global_id = ?',
          whereArgs: [gid],
        );
      }
    }
    return created;
  }

  /// المستحقات غير المدفوعة حتى [upTo] (المتأخر واليوم والقادم القريب).
  Future<List<Map<String, dynamic>>> getDueExpenses({
    DateTime? upTo,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final limit = upTo ?? DateTime.now();
    return db.rawQuery(
      '''
      SELECT e.*, c.name AS categoryName, c.kind AS categoryKind,
        u.displayName AS employeeDisplayName, u.username AS employeeUsername
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      LEFT JOIN users u ON u.id = e.employeeUserId
      WHERE e.tenantId = ? AND e.deleted_at IS NULL AND e.status = 'pending'
        AND IFNULL(e.dueDate, substr(e.occurredAt, 1, 10)) <= ?
      ORDER BY IFNULL(e.dueDate, e.occurredAt) ASC, e.id ASC
      ''',
      [tenantId, _dayKey(limit)],
    );
  }

  // ── إدارة التصنيفات ──────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> getAllExpenseCategories({
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    return db.rawQuery(
      '''
      SELECT c.*,
        (SELECT COUNT(*) FROM expenses e
          WHERE e.categoryId = c.id AND e.deleted_at IS NULL) AS useCount
      FROM expense_categories c
      WHERE c.tenantId = ? AND c.deleted_at IS NULL
      ORDER BY c.isActive DESC, c.sortOrder ASC, c.id ASC
      ''',
      [tenantId],
    );
  }

  /// تصنيف جديد، أو يعيد إظهار تصنيف مخفي بنفس الاسم.
  Future<int> addExpenseCategory({
    required String name,
    String? kind,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError('name');
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existing = await db.query('expense_categories',
        columns: ['id'], where: 'tenantId = ? AND name = ?', whereArgs: [tenantId, n], limit: 1);
    if (existing.isNotEmpty) {
      final id = (existing.first['id'] as num).toInt();
      await db.update(
        'expense_categories',
        {'isActive': 1, 'deleted_at': null, 'updatedAt': nowIso},
        where: 'id = ?',
        whereArgs: [id],
      );
      CloudSyncService.instance.scheduleSyncSoon();
      return id;
    }
    final maxRow = await db.rawQuery(
      'SELECT IFNULL(MAX(sortOrder), 0) AS m FROM expense_categories WHERE tenantId = ?',
      [tenantId],
    );
    final id = await db.insert('expense_categories', {
      'global_id': const Uuid().v4(),
      'tenantId': tenantId,
      'name': n,
      'kind': kind ?? ExpenseKind.fromName(n),
      'icon': ExpenseKind.iconFor(n),
      'sortOrder': ((maxRow.first['m'] as num?)?.toInt() ?? 0) + 1,
      'isActive': 1,
      'isSystem': 0,
      'createdAt': nowIso,
      'updatedAt': nowIso,
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return id;
  }

  /// إعادة تسمية أو تغيير نوع أو إخفاء. التصنيف النظامي لا يُخفى.
  Future<bool> updateExpenseCategory({
    required int id,
    String? name,
    String? kind,
    bool? isActive,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final rows = await db.query('expense_categories', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return false;
    final isSystem = ((rows.first['isSystem'] as num?)?.toInt() ?? 0) == 1;
    if (isSystem && isActive == false) return false;
    final values = <String, Object?>{
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
    };
    final n = name?.trim();
    if (n != null && n.isNotEmpty) values['name'] = n;
    if (kind != null && !isSystem) values['kind'] = kind;
    if (isActive != null) values['isActive'] = isActive ? 1 : 0;
    try {
      await db.update('expense_categories', values, where: 'id = ?', whereArgs: [id]);
    } on DatabaseException {
      return false; // اسم مكرر
    }
    await _ensureCategoryGlobalId(db, id);
    CloudSyncService.instance.scheduleSyncSoon();
    return true;
  }

  Future<void> reorderExpenseCategories(List<int> idsInOrder) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    await db.transaction((txn) async {
      for (var i = 0; i < idsInOrder.length; i++) {
        await txn.update(
          'expense_categories',
          {'sortOrder': i + 1, 'updatedAt': nowIso},
          where: 'id = ?',
          whereArgs: [idsInOrder[i]],
        );
      }
    });
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// التصنيفات مرتبة بالأكثر استعمالاً في آخر 90 يوماً (شريط النموذج).
  Future<List<int>> mostUsedExpenseCategoryIds({int tenantId = 1, int limit = 6}) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final since = DateTime.now().subtract(const Duration(days: 90)).toIso8601String();
    final rows = await db.rawQuery(
      '''
      SELECT categoryId, COUNT(*) AS n FROM expenses
      WHERE tenantId = ? AND deleted_at IS NULL AND occurredAt >= ?
      GROUP BY categoryId ORDER BY n DESC LIMIT ?
      ''',
      [tenantId, since, limit],
    );
    return [for (final r in rows) (r['categoryId'] as num).toInt()];
  }

  /// مجموع ما صُرف لموظف في شهر [month] (رواتب وسلف ومكافآت مدفوعة).
  Future<({double total, double salary, double advance, double bonus})>
      employeeExpensesForMonth({
    required int employeeUserId,
    DateTime? month,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    final m = month ?? DateTime.now();
    final from = DateTime(m.year, m.month, 1).toIso8601String();
    final to = DateTime(m.year, m.month + 1, 1).toIso8601String();
    final rows = await db.rawQuery(
      '''
      SELECT IFNULL(salaryKind, 'salary') AS k, SUM(amount) AS s FROM expenses
      WHERE tenantId = ? AND deleted_at IS NULL AND status = 'paid'
        AND employeeUserId = ? AND occurredAt >= ? AND occurredAt < ?
      GROUP BY k
      ''',
      [tenantId, employeeUserId, from, to],
    );
    double v(String k) {
      for (final r in rows) {
        if (r['k'] == k) return (r['s'] as num?)?.toDouble() ?? 0;
      }
      return 0;
    }

    final salary = v('salary'), advance = v('advance'), bonus = v('bonus');
    return (total: salary + advance + bonus, salary: salary, advance: advance, bonus: bonus);
  }

  Future<double> sumExpenses({
    required DateTime from,
    required DateTime to,
    int tenantId = 1,
  }) {
    return sumExpensesFiltered(
      from: from,
      to: to,
      status: 'paid',
      tenantId: tenantId,
    );
  }

  Future<List<Map<String, dynamic>>> sumExpensesByCategory({
    required DateTime from,
    required DateTime to,
    String? status,
    int? categoryId,
    String? query,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await _ensureSupplierApTables(db);
    final f = _expenseFilter(
      from: from,
      to: to,
      tenantId: tenantId,
      categoryId: categoryId,
      status: status,
      query: query,
    );
    return db.rawQuery('''
      SELECT 
        e.categoryId AS categoryId,
        c.name AS categoryName,
        COALESCE(SUM(e.amount), 0) AS total
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      WHERE ${f.where.join(' AND ')}
      GROUP BY e.categoryId, c.name
      ORDER BY total DESC
    ''', f.args);
  }

  Future<List<Map<String, dynamic>>> sumExpensesDailyByCategory({
    required DateTime from,
    required DateTime to,
    String? status,
    int? categoryId,
    String? query,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await _ensureSupplierApTables(db);
    final f = _expenseFilter(
      from: from,
      to: to,
      tenantId: tenantId,
      categoryId: categoryId,
      status: status,
      query: query,
    );
    return db.rawQuery('''
      SELECT 
        substr(e.occurredAt, 1, 10) AS d,
        c.name AS categoryName,
        COALESCE(SUM(e.amount), 0) AS total
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      WHERE ${f.where.join(' AND ')}
      GROUP BY substr(e.occurredAt, 1, 10), c.name
      ORDER BY d ASC
    ''', f.args);
  }

  Future<List<Map<String, dynamic>>> sumExpensesDaily({
    required DateTime from,
    required DateTime to,
    String? status,
    int? categoryId,
    String? query,
    int tenantId = 1,
  }) async {
    final db = await database;
    await ensureExpensesSchema(db);
    await _ensureSupplierApTables(db);
    final f = _expenseFilter(
      from: from,
      to: to,
      tenantId: tenantId,
      categoryId: categoryId,
      status: status,
      query: query,
    );
    return db.rawQuery('''
      SELECT substr(e.occurredAt, 1, 10) AS d,
             COALESCE(SUM(e.amount), 0) AS total
      FROM expenses e
      JOIN expense_categories c ON c.id = e.categoryId
      WHERE ${f.where.join(' AND ')}
      GROUP BY substr(e.occurredAt, 1, 10)
      ORDER BY d ASC
    ''', f.args);
  }
}

extension DbExpensesEmployees on DatabaseHelper {
  Future<List<Map<String, dynamic>>> searchEmployeesForExpense({
    String query = '',
    int limit = 30,
  }) async {
    final db = await database;
    final q = query.trim();
    final where = <String>['IFNULL(isActive, 1) = 1'];
    final args = <Object?>[];
    if (q.isNotEmpty) {
      where.add(
        '(COALESCE(displayName, "") LIKE ? OR COALESCE(username, "") LIKE ? OR COALESCE(phone, "") LIKE ?)',
      );
      args.addAll(['%$q%', '%$q%', '%$q%']);
    }
    return db.query(
      'users',
      columns: ['id', 'username', 'displayName', 'jobTitle', 'phone'],
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'COALESCE(displayName, username) ASC',
      limit: limit,
    );
  }

  Future<Map<String, dynamic>?> getEmployeeById(int id) async {
    final db = await database;
    final rows = await db.query(
      'users',
      columns: ['id', 'username', 'displayName', 'jobTitle', 'phone'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }
}

