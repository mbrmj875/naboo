import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// سجل الاستيراد على الجهاز فقط (ق6): يُعرف منه ماذا دخل وماذا تغيّر، فيمكن
/// التراجع. لا يُزامن (انظر `SyncTables.localOnly`)، فالتراجع من نفس الجهاز.
class ImportStagingStore {
  ImportStagingStore._();

  static const batches = 'import_batches';
  static const rows = 'import_rows';
  static const templates = 'import_templates';

  /// اختيارات الدمج: اسم في ملف ← مادة في المحل (يُتذكَّر في الاستيراد التالي).
  static const nameLinks = 'import_name_links';

  /// كم يوماً يبقى التراجع ممكناً.
  static const undoDays = 7;

  /// بعدها يُحذف السجل نفسه.
  static const keepDays = 30;

  static Future<void> ensureSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $batches (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        tenant_id INTEGER NOT NULL,
        entity TEXT NOT NULL,
        file_name TEXT,
        source_kind TEXT,
        sheet TEXT,
        actor TEXT,
        status TEXT NOT NULL,
        policy_json TEXT,
        summary_json TEXT,
        created_at TEXT NOT NULL,
        committed_at TEXT,
        undone_at TEXT
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $rows (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        batch_id INTEGER NOT NULL,
        source_row INTEGER NOT NULL,
        action TEXT NOT NULL,
        reason TEXT,
        warnings TEXT,
        raw_json TEXT,
        product_id INTEGER,
        product_gid TEXT,
        before_json TEXT,
        qty_delta REAL NOT NULL DEFAULT 0,
        after_json TEXT,
        undo_status TEXT,
        undo_reason TEXT
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_import_rows_batch ON $rows (batch_id)',
    );
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $templates (
        signature TEXT PRIMARY KEY,
        entity TEXT NOT NULL,
        mapping_json TEXT NOT NULL,
        used_at TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $nameLinks (
        tenant_id INTEGER NOT NULL,
        name_key TEXT NOT NULL,
        product_id INTEGER NOT NULL,
        used_at TEXT NOT NULL,
        PRIMARY KEY (tenant_id, name_key)
      )
    ''');
  }

  /// يحفظ ما اختار صاحب المحل دمجه: [links] اسم موحَّد ← رقم المادة.
  static Future<void> rememberMerges(
    DatabaseExecutor db,
    int tenantId,
    Map<String, int> links,
  ) async {
    if (links.isEmpty) return;
    final now = DateTime.now().toUtc().toIso8601String();
    final b = db.batch();
    for (final e in links.entries) {
      b.insert(nameLinks, {
        'tenant_id': tenantId,
        'name_key': e.key,
        'product_id': e.value,
        'used_at': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await b.commit(noResult: true);
  }

  /// يمحو التذكّر لأسماء اختار صاحب المحل أن تبقى مواد جديدة.
  static Future<void> forgetMerges(
    DatabaseExecutor db,
    int tenantId,
    Iterable<String> nameKeys,
  ) async {
    final keys = nameKeys.toList();
    for (var i = 0; i < keys.length; i += 500) {
      final part = keys.sublist(
        i,
        i + 500 > keys.length ? keys.length : i + 500,
      );
      await db.delete(
        nameLinks,
        where:
            'tenant_id = ? AND name_key IN (${List.filled(part.length, '?').join(',')})',
        whereArgs: [tenantId, ...part],
      );
    }
  }

  /// اسم موحَّد ← رقم المادة التي دُمج معها سابقاً.
  static Future<Map<String, int>> mergeLinks(
    DatabaseExecutor db,
    int tenantId,
  ) async {
    try {
      final r = await db.query(
        nameLinks,
        columns: ['name_key', 'product_id'],
        where: 'tenant_id = ?',
        whereArgs: [tenantId],
      );
      return {
        for (final x in r)
          x['name_key'] as String: (x['product_id'] as num).toInt(),
      };
    } catch (_) {
      // جهاز لم يُنشئ الجدول بعد.
      return const {};
    }
  }

  static Future<int> createBatch(
    DatabaseExecutor db, {
    required int tenantId,
    required String entity,
    required String? fileName,
    required String? sourceKind,
    required String? sheet,
    required String? actor,
    required Map<String, Object?> policy,
  }) => db.insert(batches, {
    'tenant_id': tenantId,
    'entity': entity,
    'file_name': fileName,
    'source_kind': sourceKind,
    'sheet': sheet,
    'actor': actor,
    'status': 'committing',
    'policy_json': jsonEncode(policy),
    'created_at': DateTime.now().toUtc().toIso8601String(),
  });

  static Future<void> finishBatch(
    DatabaseExecutor db,
    int batchId, {
    required Map<String, Object?> summary,
  }) => db.update(
    batches,
    {
      'status': 'committed',
      'summary_json': jsonEncode(summary),
      'committed_at': DateTime.now().toUtc().toIso8601String(),
    },
    where: 'id = ?',
    whereArgs: [batchId],
  );

  static Future<Map<String, Object?>?> batch(
    DatabaseExecutor db,
    int id,
  ) async {
    final r = await db.query(
      batches,
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return r.isEmpty ? null : r.first;
  }

  /// دفعات هذا الحساب، الأحدث أولاً.
  static Future<List<Map<String, Object?>>> recentBatches(
    DatabaseExecutor db, {
    required int tenantId,
    String? entity,
    int limit = 20,
  }) => db.query(
    batches,
    where: entity == null ? 'tenant_id = ?' : 'tenant_id = ? AND entity = ?',
    whereArgs: [tenantId, if (entity != null) entity],
    orderBy: 'id DESC',
    limit: limit,
  );

  static Future<String?> templateFor(
    DatabaseExecutor db,
    String signature,
  ) async {
    final r = await db.query(
      templates,
      columns: ['mapping_json'],
      where: 'signature = ?',
      whereArgs: [signature],
      limit: 1,
    );
    return r.isEmpty ? null : r.first['mapping_json'] as String?;
  }

  static Future<void> saveTemplate(
    DatabaseExecutor db, {
    required String signature,
    required String entity,
    required Map<String, Object?> mapping,
  }) => db.insert(templates, {
    'signature': signature,
    'entity': entity,
    'mapping_json': jsonEncode(mapping),
    'used_at': DateTime.now().toUtc().toIso8601String(),
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  /// يحذف سجلات أقدم من [keepDays] (التراجع عنها لم يعد ممكناً).
  static Future<void> purgeOld(DatabaseExecutor db) async {
    final cutoff = DateTime.now()
        .toUtc()
        .subtract(const Duration(days: keepDays))
        .toIso8601String();
    await db.rawDelete(
      'DELETE FROM $rows WHERE batch_id IN '
      '(SELECT id FROM $batches WHERE created_at < ?)',
      [cutoff],
    );
    await db.delete(batches, where: 'created_at < ?', whereArgs: [cutoff]);
  }
}
