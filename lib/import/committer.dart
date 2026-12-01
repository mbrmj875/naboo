import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/new_product_extra_unit.dart';
import '../owner/models/owner_section_ttl.dart';
import '../owner/owner_command_center_refresh_bridge.dart';
import '../owner/services/business_audit_log_service.dart';
import '../services/cloud_sync_service.dart';
import '../services/database_helper.dart';
import '../services/product_repository.dart';
import '../services/stock/stock_engine.dart';
import '../utils/iqd_money.dart';
import 'column_mapper.dart';
import 'product_preview.dart';
import 'staging_store.dart';

class ImportCommitFailure {
  const ImportCommitFailure(this.sourceRow, this.name, this.reasonAr);

  final int sourceRow;
  final String name;
  final String reasonAr;
}

class ImportCommitResult {
  const ImportCommitResult({
    required this.batchId,
    required this.inserted,
    required this.updated,
    required this.unchanged,
    required this.notImported,
    required this.createdCategories,
    required this.failures,
    required this.elapsed,
  });

  final int batchId;
  final int inserted;
  final int updated;
  final int unchanged;

  /// مرفوض في المعاينة + مستبعد + فشل عند الحفظ.
  final int notImported;
  final int createdCategories;
  final List<ImportCommitFailure> failures;
  final Duration elapsed;
}

/// يحفظ المعاينة على دفعات: كل [chunk] سطراً في معاملة واحدة، وداخلها نقطة
/// حفظ لكل سطر (سطر يفشل يُلغى وحده بكل ما كتبه). كل كتابة عبر
/// [ProductRepository] بنفس قواعد شاشة إضافة الصنف، والكمية حركة مخزون
/// بنوع «استيراد» تحمل رقم الدفعة، وكل سطر يُسجَّل للتراجع.
class ProductImportCommitter {
  ProductImportCommitter({
    ProductRepository? products,
    DatabaseHelper? dbHelper,
  }) : _products = products ?? ProductRepository(),
       _dbHelper = dbHelper ?? DatabaseHelper();

  static const chunk = 500;

  final ProductRepository _products;
  final DatabaseHelper _dbHelper;

  Future<ImportCommitResult> commit(
    ImportPreview preview, {
    required int tenantId,
    required String? fileName,
    String? sourceKind,
    String? actor,
    void Function(int done, int total)? onProgress,
  }) async {
    final sw = Stopwatch()..start();
    final db = await _dbHelper.database;
    final rows = preview.rows;

    // 1) التصنيفات أولاً (قليلة)، ويُحفظ ما أُنشئ منها للتراجع.
    final categoryIds = <String, int?>{};
    final createdCategoryIds = <int>[];
    Future<void> category(String name) async {
      final n = name.trim();
      if (n.isEmpty || categoryIds.containsKey(n)) return;
      final r = await _products.getOrCreateCategoryForImport(
        n,
        tenantId: tenantId,
      );
      categoryIds[n] = r.id;
      if (r.created && r.id != null) createdCategoryIds.add(r.id!);
    }

    for (final r in rows) {
      if (r.action == PreviewAction.insert) {
        await category(r.draft!.category);
      } else if (r.action == PreviewAction.update) {
        final c = r.changes['category'];
        if (c is String) await category(c);
      }
    }

    final batchId = await ImportStagingStore.createBatch(
      db,
      tenantId: tenantId,
      entity: 'product',
      fileName: fileName,
      sourceKind: sourceKind,
      sheet: preview.table.name,
      actor: actor,
      policy: preview.policy.toJson(),
    );
    final ref = 'import:$batchId';

    var inserted = 0;
    var updated = 0;
    var unchanged = 0;
    var notImported = 0;
    final failures = <ImportCommitFailure>[];
    var done = 0;
    onProgress?.call(0, rows.length);

    try {
      for (var start = 0; start < rows.length; start += chunk) {
        final end = start + chunk > rows.length ? rows.length : start + chunk;
        final part = rows.sublist(start, end);
        var pInserted = 0;
        var pUpdated = 0;
        var pUnchanged = 0;
        var pNot = 0;
        final pFailures = <ImportCommitFailure>[];

        await db.transaction((txn) async {
          for (final r in part) {
            Future<void> log(
              String action, {
              String? reason,
              int? productId,
              String? gid,
              Map<String, Object?>? before,
              Map<String, Object?>? after,
              double qtyDelta = 0,
            }) => txn.insert(ImportStagingStore.rows, {
              'batch_id': batchId,
              'source_row': r.sourceRow,
              'action': action,
              'reason': reason,
              'warnings': r.warnings.isEmpty
                  ? null
                  : r.warnings.map((w) => w.name).join(','),
              'raw_json': jsonEncode(r.raw),
              'product_id': productId,
              'product_gid': gid,
              'before_json': before == null ? null : jsonEncode(before),
              'after_json': after == null ? null : jsonEncode(after),
              'qty_delta': qtyDelta,
            });

            switch (r.action) {
              case PreviewAction.reject:
                pNot++;
                await log('reject', reason: r.reject?.name);
                continue;
              case PreviewAction.skip:
                pNot++;
                await log('skip');
                continue;
              case PreviewAction.unchanged:
                pUnchanged++;
                await log('unchanged', productId: r.existing?.id);
                continue;
              case PreviewAction.insert:
              case PreviewAction.update:
                break;
            }

            await txn.execute('SAVEPOINT import_row');
            try {
              final ({
                int id,
                String gid,
                Map<String, Object?>? before,
                Map<String, Object?> after,
                double delta,
              })
              w;
              if (r.action == PreviewAction.insert) {
                w = await _insert(txn, r, tenantId, categoryIds, ref, actor);
              } else {
                w = await _update(
                  txn,
                  r,
                  tenantId,
                  categoryIds,
                  preview.policy,
                  ref,
                  actor,
                );
              }
              await txn.execute('RELEASE SAVEPOINT import_row');
              await log(
                r.action == PreviewAction.insert ? 'insert' : 'update',
                productId: w.id,
                gid: w.gid,
                before: w.before,
                after: w.after,
                qtyDelta: w.delta,
              );
              if (r.action == PreviewAction.insert) {
                pInserted++;
              } else {
                pUpdated++;
              }
            } catch (e) {
              await txn.execute('ROLLBACK TO SAVEPOINT import_row');
              await txn.execute('RELEASE SAVEPOINT import_row');
              final why = _failureAr(e);
              pNot++;
              pFailures.add(
                ImportCommitFailure(r.sourceRow, r.draft?.name ?? '', why),
              );
              await log('failed', reason: why);
            }
          }
        });

        // تُحسب الدفعة بعد نجاح معاملتها فقط.
        inserted += pInserted;
        updated += pUpdated;
        unchanged += pUnchanged;
        notImported += pNot;
        failures.addAll(pFailures);
        done = end;
        onProgress?.call(done, rows.length);
      }
    } catch (_) {
      // توقف في منتصف الحفظ: ما حُفظ من دفعات سابقة باقٍ ومسجّل، فتُعلَّم
      // الدفعة «توقفت» ليمكن التراجع عنها، ويُزامن ما حُفظ.
      try {
        await db.update(
          ImportStagingStore.batches,
          {
            'status': 'stopped',
            'summary_json': jsonEncode({
              'total': rows.length,
              'inserted': inserted,
              'updated': updated,
              'unchanged': unchanged,
              'not_imported': notImported,
              'failed': failures.length,
              'created_categories': createdCategoryIds,
              'stopped_at_row': done,
            }),
            'committed_at': DateTime.now().toUtc().toIso8601String(),
          },
          where: 'id = ?',
          whereArgs: [batchId],
        );
      } catch (_) {}
      if (inserted + updated > 0) CloudSyncService.instance.scheduleSyncSoon();
      rethrow;
    }

    final summary = <String, Object?>{
      'total': rows.length,
      'inserted': inserted,
      'updated': updated,
      'unchanged': unchanged,
      'not_imported': notImported,
      'failed': failures.length,
      'created_categories': createdCategoryIds,
      'ms': sw.elapsedMilliseconds,
    };
    await ImportStagingStore.finishBatch(db, batchId, summary: summary);
    // اختيارات الدمج تُتذكَّر للاستيراد التالي، و«مادة جديدة» تمحو ما سبق.
    final merged = <String, int>{};
    final keptNew = <String>[];
    for (final r in rows) {
      final alt = r.altExisting;
      if (alt == null || r.draft == null) continue;
      if (r.existing?.id == alt.id &&
          (r.action == PreviewAction.update ||
              r.action == PreviewAction.unchanged)) {
        merged[r.draft!.nameKey] = alt.id;
      } else if (r.action == PreviewAction.insert) {
        keptNew.add(r.draft!.nameKey);
      }
    }
    try {
      await ImportStagingStore.rememberMerges(db, tenantId, merged);
      await ImportStagingStore.forgetMerges(db, tenantId, keptNew);
    } catch (_) {}
    await ImportStagingStore.saveTemplate(
      db,
      signature: ColumnMapper.headerSignature(preview.table),
      entity: 'product',
      mapping: preview.mapping.toJson(),
    );
    try {
      await ImportStagingStore.purgeOld(db);
    } catch (_) {}

    // مرة واحدة للدفعة كلها.
    CloudSyncService.instance.scheduleSyncSoon();
    if (inserted + updated > 0) {
      OwnerCommandCenterRefreshBridge.instance.invalidateSections([
        OwnerSectionIds.inventoryValue,
        OwnerSectionIds.inventoryShortages,
      ]);
      try {
        await BusinessAuditLogService.instance.record(
          eventType: 'product_import',
          entityType: 'import_batch',
          entityId: '$batchId',
          newValueJson: jsonEncode(summary),
          tenantId: tenantId,
        );
      } catch (_) {}
    }

    return ImportCommitResult(
      batchId: batchId,
      inserted: inserted,
      updated: updated,
      unchanged: unchanged,
      notImported: notImported,
      createdCategories: createdCategoryIds.length,
      failures: failures,
      elapsed: sw.elapsed,
    );
  }

  Future<
    ({
      int id,
      String gid,
      Map<String, Object?>? before,
      Map<String, Object?> after,
      double delta,
    })
  >
  _insert(
    DatabaseExecutor txn,
    PreviewRow r,
    int tenantId,
    Map<String, int?> categoryIds,
    String ref,
    String? actor,
  ) async {
    final d = r.draft!;
    final id = await _products.insertProductComplete(
      name: d.name,
      barcode: d.barcode.isEmpty ? null : d.barcode,
      categoryId: categoryIds[d.category.trim()],
      tenantId: tenantId,
      buyPrice: d.buyPrice ?? 0,
      sellPrice: d.sellPrice,
      minSellPrice: d.sellPrice,
      // الكمية تدخل بعدها حركةَ «استيراد» (ق2)، لا رقماً بلا أصل.
      qty: 0,
      lowStockThreshold: d.minQty ?? 0,
      saleUnit: d.unit,
      supplierName: d.supplier,
      buyConversionLabel: d.packLabel,
      stockBaseKind: 0,
      extraUnits: [
        if (d.pack != null)
          NewProductExtraUnit(
            unitName: d.pack!.unitName,
            factorToBase: d.pack!.factor,
            sellPrice: d.packPrice,
            minSellPrice: d.packPrice,
          ),
      ],
      inTransaction: txn,
    );
    final qty = d.qty ?? 0;
    if (qty > 0) {
      await StockEngine.move(
        txn,
        productId: id,
        place: StockPlace.shop,
        delta: qty,
        ctx: StockMoveContext(
          kind: StockMoveKind.importIn,
          ref: ref,
          actor: actor,
          unitCostFils: d.buyPrice == null
              ? null
              : IqdMoney.toFils(d.buyPrice!),
        ),
      );
    }
    final after = await _snapshot(txn, id, const [
      'name',
      'barcode',
      'sellPrice',
      'minSellPrice',
      'buyPrice',
      'categoryId',
      'buyConversionLabel',
      'lowStockThreshold',
      'supplierName',
      'isActive',
    ]);
    return (
      id: id,
      gid: (after.remove('global_id') ?? '') as String,
      before: null,
      after: after,
      delta: qty,
    );
  }

  Future<
    ({
      int id,
      String gid,
      Map<String, Object?>? before,
      Map<String, Object?> after,
      double delta,
    })
  >
  _update(
    DatabaseExecutor txn,
    PreviewRow r,
    int tenantId,
    Map<String, int?> categoryIds,
    ImportPolicy policy,
    String ref,
    String? actor,
  ) async {
    final id = r.existing!.id;
    final changes = <String, Object?>{};
    for (final e in r.changes.entries) {
      if (e.key == 'category') {
        final cid = categoryIds[(e.value as String).trim()];
        if (cid != null) changes['categoryId'] = cid;
      } else {
        changes[e.key] = e.value;
      }
    }
    final before = await _snapshot(txn, id, changes.keys.toList());
    final gid = (before.remove('global_id') ?? '') as String;
    final currentQty = await _qty(txn, id);
    await _products.applyImportChanges(
      productId: id,
      tenantId: tenantId,
      changes: changes,
      txn: txn,
    );
    // الكمية تُحسب من رصيد اللحظة (قد تكون تغيّرت منذ المعاينة).
    final q = r.draft!.qty;
    final delta = switch (policy.qtyOnUpdate) {
      QtyPolicy.keep => 0.0,
      QtyPolicy.replace => q == null ? 0.0 : q - currentQty,
      QtyPolicy.add => q ?? 0.0,
    };
    if (delta.abs() > 1e-9) {
      await StockEngine.move(
        txn,
        productId: id,
        place: StockPlace.shop,
        delta: delta,
        ctx: StockMoveContext(
          kind: StockMoveKind.importIn,
          ref: ref,
          actor: actor,
        ),
      );
    }
    final after = await _snapshot(txn, id, changes.keys.toList());
    after.remove('global_id');
    return (id: id, gid: gid, before: before, after: after, delta: delta);
  }

  static Future<Map<String, Object?>> _snapshot(
    DatabaseExecutor txn,
    int id,
    List<String> cols,
  ) async {
    final r = await txn.query(
      'products',
      columns: {...cols, 'global_id'}.toList(),
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (r.isEmpty) throw StateError('product_not_found');
    return Map<String, Object?>.from(r.first);
  }

  static Future<double> _qty(DatabaseExecutor txn, int id) async {
    final r = await txn.query(
      'products',
      columns: ['qty'],
      where: 'id = ?',
      whereArgs: [id],
    );
    return (r.first['qty'] as num?)?.toDouble() ?? 0;
  }

  static String _failureAr(Object e) {
    if (e is StateError) {
      if (e.message == 'duplicate_barcode')
        return 'الباركود مستعمل لمادة أو وحدة أخرى';
      if (e.message == 'bad_unit_factor') return 'عدد حبات العبوة غير صالح';
      return 'تعذر الحفظ: ${e.message}';
    }
    return 'تعذر الحفظ';
  }
}
