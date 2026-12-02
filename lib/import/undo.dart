import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../owner/models/owner_section_ttl.dart';
import '../owner/owner_command_center_refresh_bridge.dart';
import '../owner/services/business_audit_log_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/database_helper.dart';
import '../services/price_list_repository.dart';
import '../services/product_repository.dart';
import '../services/stock/stock_engine.dart';
import '../services/stock_ledger.dart';
import 'staging_store.dart';

/// سطر لم يُتراجع عنه، ولماذا.
class UndoKept {
  const UndoKept(this.sourceRow, this.name, this.reasonAr);

  final int sourceRow;
  final String name;
  final String reasonAr;
}

class UndoResult {
  const UndoResult({
    required this.removed,
    required this.restored,
    required this.kept,
    required this.categoriesRemoved,
  });

  /// مواد جديدة أُزيلت (عُطّلت) وكميتها أُرجعت.
  final int removed;

  /// مواد موجودة أُعيدت قيمها كما كانت قبل الاستيراد.
  final int restored;
  final List<UndoKept> kept;
  final int categoriesRemoved;
}

class ImportUndoException implements Exception {
  const ImportUndoException(this.messageAr);

  final String messageAr;

  @override
  String toString() => 'ImportUndoException($messageAr)';
}

/// التراجع عن دفعة استيراد (ق6).
///
/// - مادة جديدة لم يمسها شيء بعد الاستيراد: تُرجع كميتها بحركة «تراجع عن
///   استيراد» ثم تُعطَّل (الحذف العادي في نابو) فيصل ذلك للأجهزة الأخرى.
/// - مادة بيعت أو تحركت كميتها بعد الاستيراد: تبقى، ويُقال لماذا.
/// - مادة موجودة حُدّثت: تعود كل قيمة كما كانت، إلا ما عدّله أحد بعد
///   الاستيراد. والكمية تُرجع فقط إن لم تتحرك بعده.
/// - متاح [ImportStagingStore.undoDays] أيام، ومن نفس الجهاز (السجل محلي).
class ImportUndo {
  ImportUndo({ProductRepository? products, DatabaseHelper? dbHelper})
    : _products = products ?? ProductRepository(),
      _dbHelper = dbHelper ?? DatabaseHelper();

  static const chunk = 500;

  final ProductRepository _products;
  final DatabaseHelper _dbHelper;

  /// null = ممكن، وإلا سبب المنع بالعربي.
  static String? blockReason(Map<String, Object?> batch, {DateTime? now}) {
    final status = batch['status'] as String?;
    if (status == 'undone' || status == 'partially_undone') {
      return 'تم التراجع عن هذه الدفعة من قبل.';
    }
    final at = DateTime.tryParse(
      (batch['committed_at'] ?? batch['created_at'] ?? '').toString(),
    );
    if (at == null) return 'الدفعة لم تكتمل.';
    final age = (now ?? DateTime.now()).toUtc().difference(at);
    // «committing» لأكثر من دقائق = أُغلق التطبيق في منتصف الحفظ: ما حُفظ
    // مسجّل سطراً سطراً، فيمكن التراجع عنه مثل «stopped».
    if (status == 'committing' && age < const Duration(minutes: 10)) {
      return 'الحفظ ما زال جارياً.';
    }
    if (status != 'committed' &&
        status != 'stopped' &&
        status != 'committing') {
      return 'الدفعة لم تكتمل.';
    }
    if (age > const Duration(days: ImportStagingStore.undoDays)) {
      return 'مرّ أكثر من ${ImportStagingStore.undoDays} أيام على الاستيراد.';
    }
    return null;
  }

  Future<UndoResult> undo(
    int batchId, {
    required int tenantId,
    String? actor,
    void Function(int done, int total)? onProgress,
  }) async {
    final db = await _dbHelper.database;
    final batch = await ImportStagingStore.batch(db, batchId);
    if (batch == null || (batch['tenant_id'] as num?)?.toInt() != tenantId) {
      throw const ImportUndoException('هذه الدفعة غير موجودة على هذا الجهاز.');
    }
    final block = blockReason(batch);
    if (block != null) throw ImportUndoException(block);

    final batchStart = batch['created_at'] as String;
    final ref = 'import:$batchId';
    final rows = await db.query(
      ImportStagingStore.rows,
      where:
          "batch_id = ? AND action IN ('insert', 'update') "
          'AND undo_status IS NULL',
      whereArgs: [batchId],
      orderBy: 'id DESC',
    );

    var removed = 0;
    var restored = 0;
    final kept = <UndoKept>[];
    onProgress?.call(0, rows.length);

    for (var start = 0; start < rows.length; start += chunk) {
      final end = start + chunk > rows.length ? rows.length : start + chunk;
      final part = rows.sublist(start, end);
      var pRemoved = 0;
      var pRestored = 0;
      final pKept = <UndoKept>[];
      await db.transaction((txn) async {
        for (final r in part) {
          final rowId = (r['id'] as num).toInt();
          final srcRow = (r['source_row'] as num).toInt();
          Future<void> mark(String status, [String? reason]) => txn.update(
            ImportStagingStore.rows,
            {'undo_status': status, 'undo_reason': reason},
            where: 'id = ?',
            whereArgs: [rowId],
          );

          await txn.execute('SAVEPOINT undo_row');
          try {
            final out = r['action'] == 'insert'
                ? await _undoInsert(txn, r, tenantId, ref, batchStart, actor)
                : await _undoUpdate(txn, r, tenantId, ref, batchStart, actor);
            await txn.execute('RELEASE SAVEPOINT undo_row');
            if (out.keptReason != null) {
              pKept.add(UndoKept(srcRow, out.name, out.keptReason!));
              await mark(out.done ? 'partial' : 'kept', out.keptReason);
            } else {
              await mark('done');
            }
            if (out.done) {
              if (r['action'] == 'insert') {
                pRemoved++;
              } else {
                pRestored++;
              }
            }
          } catch (e) {
            await txn.execute('ROLLBACK TO SAVEPOINT undo_row');
            await txn.execute('RELEASE SAVEPOINT undo_row');
            const why = 'تعذر التراجع عن هذا السطر';
            pKept.add(UndoKept(srcRow, '', why));
            await mark('kept', why);
          }
        }
      });
      removed += pRemoved;
      restored += pRestored;
      kept.addAll(pKept);
      onProgress?.call(end, rows.length);
    }

    // تصنيفات أنشأتها الدفعة وصارت فارغة.
    var categoriesRemoved = 0;
    final summary = _json(batch['summary_json']);
    final cats =
        (summary['created_categories'] as List?)?.whereType<num>() ?? const [];
    await db.transaction((txn) async {
      for (final c in cats) {
        if (await _products.deactivateEmptyCategoryFromImport(c.toInt(), txn)) {
          categoriesRemoved++;
        }
      }
    });

    // قوائم أسعار أنشأتها الدفعة وصارت فارغة.
    final lists =
        (summary['created_price_lists'] as List?)?.whereType<num>() ?? const [];
    if (lists.isNotEmpty) {
      await PriceListRepository.ensureUnitSchema(db);
      for (final l in lists) {
        final used = await db.rawQuery(
          'SELECT 1 FROM price_list_items WHERE priceListId = ? '
          'UNION ALL SELECT 1 FROM ${PriceListRepository.unitTable} '
          'WHERE priceListId = ? LIMIT 1',
          [l, l],
        );
        if (used.isEmpty) {
          await db.delete(
            'price_lists',
            where: 'id = ? AND tenantId = ? AND isDefault = 0',
            whereArgs: [l, tenantId],
          );
        }
      }
    }

    // فلاتر أضافتها الدفعة إلى «قائمة الفلاتر» في بطاقة تبديل الزيت.
    final filters =
        (summary['created_filter_entries'] as List?)?.whereType<num>() ??
        const [];
    if (filters.isNotEmpty) {
      final now = DateTime.now().toUtc().toIso8601String();
      for (final f in filters) {
        await db.update(
          'oil_change_filter_catalog',
          {'deletedAt': now, 'updatedAt': now},
          where: 'id = ? AND tenantId = ? AND deletedAt IS NULL',
          whereArgs: [f, tenantId],
        );
      }
    }

    // ماركات أنشأتها الدفعة ولم تبق عليها مادة حيّة.
    final brands =
        (summary['created_brands'] as List?)?.whereType<num>() ?? const [];
    for (final b in brands) {
      final used = await db.rawQuery(
        'SELECT 1 FROM products WHERE brandId = ? AND isActive = 1 LIMIT 1',
        [b],
      );
      if (used.isEmpty) await _products.deleteBrand(b.toInt());
    }

    await db.update(
      ImportStagingStore.batches,
      {
        'status': kept.isEmpty ? 'undone' : 'partially_undone',
        'undone_at': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [batchId],
    );

    CloudSyncService.instance.scheduleSyncSoon();
    OwnerCommandCenterRefreshBridge.instance.invalidateSections([
      OwnerSectionIds.inventoryValue,
      OwnerSectionIds.inventoryShortages,
    ]);
    try {
      await BusinessAuditLogService.instance.record(
        eventType: 'product_import_undo',
        entityType: 'import_batch',
        entityId: '$batchId',
        newValueJson: jsonEncode({
          'removed': removed,
          'restored': restored,
          'kept': kept.length,
          'categories_removed': categoriesRemoved,
        }),
        tenantId: tenantId,
      );
    } catch (_) {}

    return UndoResult(
      removed: removed,
      restored: restored,
      kept: kept,
      categoriesRemoved: categoriesRemoved,
    );
  }

  /// حركات مخزون لهذه المادة بعد بدء الدفعة ليست من الدفعة نفسها.
  static Future<bool> _movedSince(
    DatabaseExecutor txn,
    String gid,
    String ref,
    String since,
  ) async {
    final r = await txn.rawQuery(
      'SELECT 1 FROM ${StockLedger.table} WHERE product_global_id = ? '
      'AND created_at >= ? AND COALESCE(ref, \'\') <> ? '
      // المزامنة تكتب «افتتاحية» بفرق صفر لكل مادة جديدة: ليست حركة.
      'AND ABS(delta) > 1e-9 AND global_id NOT LIKE ? LIMIT 1',
      [gid, since, ref, '${StockLedger.openingPrefix}%'],
    );
    return r.isNotEmpty;
  }

  static Future<bool> _soldEver(
    DatabaseExecutor txn,
    int productId,
    String gid,
  ) async {
    final r = gid.isEmpty
        ? await txn.rawQuery(
            'SELECT 1 FROM invoice_items WHERE productId = ? LIMIT 1',
            [productId],
          )
        : await txn.rawQuery(
            'SELECT 1 FROM invoice_items WHERE productId = ? OR product_global_id = ? LIMIT 1',
            [productId, gid],
          );
    return r.isNotEmpty;
  }

  Future<({bool done, String? keptReason, String name})> _undoInsert(
    DatabaseExecutor txn,
    Map<String, Object?> r,
    int tenantId,
    String ref,
    String since,
    String? actor,
  ) async {
    final id = (r['product_id'] as num).toInt();
    final gid = (r['product_gid'] ?? '') as String;
    final cur = await txn.query(
      'products',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (cur.isEmpty)
      return (done: false, keptReason: 'المادة غير موجودة', name: '');
    final p = cur.first;
    final name = (p['name'] ?? '').toString();
    if (((p['isActive'] as num?)?.toInt() ?? 1) == 0) {
      return (done: true, keptReason: null, name: name);
    }
    if (await _soldEver(txn, id, gid)) {
      return (done: false, keptReason: 'بيعت بعد الاستيراد — بقيت', name: name);
    }
    if (gid.isNotEmpty && await _movedSince(txn, gid, ref, since)) {
      return (
        done: false,
        keptReason: 'تحركت كميتها بعد الاستيراد — بقيت',
        name: name,
      );
    }
    final after = _json(r['after_json']);
    if (_editedSince(p, after)) {
      return (
        done: false,
        keptReason: 'عُدّلت بعد الاستيراد — بقيت',
        name: name,
      );
    }
    final delta = (r['qty_delta'] as num?)?.toDouble() ?? 0;
    if (delta.abs() > 1e-9) {
      await StockEngine.move(
        txn,
        productId: id,
        place: StockPlace.shop,
        delta: -delta,
        ctx: StockMoveContext(
          kind: StockMoveKind.importUndo,
          ref: ref,
          actor: actor,
        ),
      );
    }
    await _products.applyImportChanges(
      productId: id,
      tenantId: tenantId,
      changes: const {'isActive': 0},
      txn: txn,
    );
    // زيت باللتر: تُحذف لزوجته من العائلة، والعائلة التي لم يبق فيها صنف حيّ
    // تُعطَّل (أنشأها الاستيراد).
    final parent = (p['parentProductId'] as num?)?.toInt();
    if (parent != null && parent > 0) {
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.update(
        'product_oil_grades',
        {'deleted_at': now, 'updatedAt': now},
        where: 'linkedProductId = ? AND deleted_at IS NULL',
        whereArgs: [id],
      );
      final alive = await txn.rawQuery(
        'SELECT 1 FROM product_oil_grades g JOIN products c '
        'ON c.id = g.linkedProductId WHERE g.parentProductId = ? '
        'AND g.deleted_at IS NULL AND c.isActive = 1 LIMIT 1',
        [parent],
      );
      if (alive.isEmpty) {
        await _products.applyImportChanges(
          productId: parent,
          tenantId: tenantId,
          changes: const {'isActive': 0},
          txn: txn,
        );
      }
    }
    // أسعار الجملة والخاص التي كتبها الاستيراد لهذه المادة الجديدة.
    await txn.delete(
      'price_list_items',
      where: 'productId = ? AND tenantId = ?',
      whereArgs: [id, tenantId],
    );
    await PriceListRepository.ensureUnitSchema(txn);
    await txn.delete(
      PriceListRepository.unitTable,
      where: 'productId = ? AND tenantId = ?',
      whereArgs: [id, tenantId],
    );
    return (done: true, keptReason: null, name: name);
  }

  Future<({bool done, String? keptReason, String name})> _undoUpdate(
    DatabaseExecutor txn,
    Map<String, Object?> r,
    int tenantId,
    String ref,
    String since,
    String? actor,
  ) async {
    final id = (r['product_id'] as num).toInt();
    final gid = (r['product_gid'] ?? '') as String;
    final cur = await txn.query(
      'products',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (cur.isEmpty)
      return (done: false, keptReason: 'المادة غير موجودة', name: '');
    final p = cur.first;
    final name = (p['name'] ?? '').toString();
    final before = _json(r['before_json']);
    final after = _json(r['after_json']);

    // تُعاد القيم التي ما زالت كما كتبها الاستيراد فقط.
    final restore = <String, Object?>{};
    var editedLater = false;
    for (final e in before.entries) {
      if (!ProductRepository.importEditableColumns.contains(e.key)) continue;
      if (_same(p[e.key], after[e.key])) {
        restore[e.key] = e.value;
      } else {
        editedLater = true;
      }
    }
    if (restore.isNotEmpty) {
      // السعر والاسم لا يكونان فارغين.
      restore.removeWhere(
        (k, v) =>
            v == null &&
            (k == 'name' ||
                k == 'sellPrice' ||
                k == 'minSellPrice' ||
                k == 'buyPrice'),
      );
      await _products.applyImportChanges(
        productId: id,
        tenantId: tenantId,
        changes: restore,
        txn: txn,
      );
    }

    String? qtyKept;
    final delta = (r['qty_delta'] as num?)?.toDouble() ?? 0;
    if (delta.abs() > 1e-9) {
      if (gid.isNotEmpty && await _movedSince(txn, gid, ref, since)) {
        qtyKept = 'تحركت كميتها بعد الاستيراد — بقيت الكمية';
      } else {
        await StockEngine.move(
          txn,
          productId: id,
          place: StockPlace.shop,
          delta: -delta,
          ctx: StockMoveContext(
            kind: StockMoveKind.importUndo,
            ref: ref,
            actor: actor,
          ),
        );
      }
    }
    final reasons = [
      if (editedLater) 'عُدّل بعضها بعد الاستيراد — بقي كما عُدّل',
      ?qtyKept,
    ];
    return (
      done:
          restore.isNotEmpty ||
          (delta.abs() > 1e-9 && qtyKept == null) ||
          before.isEmpty,
      keptReason: reasons.isEmpty ? null : reasons.join('، '),
      name: name,
    );
  }

  static bool _editedSince(
    Map<String, Object?> current,
    Map<String, Object?> after,
  ) {
    for (final e in after.entries) {
      if (!_same(current[e.key], e.value)) return true;
    }
    return false;
  }

  static bool _same(Object? a, Object? b) {
    if (a is num && b is num) return (a - b).abs() < 1e-6;
    if (a == null || b == null) {
      final x = a?.toString().trim() ?? '';
      final y = b?.toString().trim() ?? '';
      return x == y;
    }
    return a.toString() == b.toString();
  }

  static Map<String, Object?> _json(Object? v) {
    if (v is! String || v.isEmpty) return {};
    final d = jsonDecode(v);
    return d is Map ? Map<String, Object?>.from(d) : {};
  }
}
