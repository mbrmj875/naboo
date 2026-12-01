// خطة الاستيراد، المرحلة 3: حفظ الزبائن/الموردين وأرصدتهم، والتراجع عنها.
//
// - زبون جديد: صف في `customers` (مثل شاشة إضافة الزبون) + دين افتتاحي
//   (فاتورة نوع 7) إن كان له رصيد.
// - مورد جديد: صف في `suppliers` + قائمة افتتاحية في `supplier_bills` بلا
//   أثر على المخزون.
// - موجود: تُملأ حقوله الفارغة فقط، والرصيد يُضاف فقط إن طلب صاحب المحل.
// - كل سطر يُسجَّل في سجل الاستيراد (product_id = رقم الطرف) للتراجع.

import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../owner/models/owner_section_ttl.dart';
import '../../owner/owner_command_center_refresh_bridge.dart';
import '../../services/cloud_sync_service.dart';
import '../../services/database_helper.dart';
import '../../services/sync_queue_service.dart';
import '../../services/sync_safety.dart';
import '../../services/sync_tombstones.dart';
import '../committer.dart' show ImportCommitFailure;
import '../product_preview.dart' show PreviewAction;
import '../staging_store.dart';
import '../undo.dart' show ImportUndo, ImportUndoException, UndoKept;
import 'party_preview.dart';
import 'party_schema.dart';
import 'vehicle_import.dart';
import '../../verticals/oil_change/services/vehicle_registry.dart';

class PartyCommitResult {
  const PartyCommitResult({
    required this.batchId,
    required this.kind,
    required this.inserted,
    required this.updated,
    required this.unchanged,
    required this.notImported,
    required this.balanceFils,
    required this.balanceCount,
    required this.failures,
    required this.elapsed,
  });

  final int batchId;
  final PartyKind kind;
  final int inserted;
  final int updated;
  final int unchanged;
  final int notImported;

  /// مجموع ما سُجّل من أرصدة افتتاحية، بالفلس.
  final int balanceFils;
  final int balanceCount;
  final List<ImportCommitFailure> failures;
  final Duration elapsed;
}

class PartyUndoResult {
  const PartyUndoResult({
    required this.removed,
    required this.restored,
    required this.balancesRemoved,
    required this.kept,
  });

  final int removed;
  final int restored;
  final int balancesRemoved;
  final List<UndoKept> kept;
}

class PartyImportCommitter {
  PartyImportCommitter({DatabaseHelper? dbHelper})
    : _dbHelper = dbHelper ?? DatabaseHelper();

  static const chunk = 500;
  final DatabaseHelper _dbHelper;

  Future<PartyCommitResult> commit(
    PartyPreview preview, {
    required int tenantId,
    required String? fileName,
    String? sourceKind,
    String? actor,
    void Function(int done, int total)? onProgress,
  }) async {
    final sw = Stopwatch()..start();
    final db = await _dbHelper.database;
    final kind = preview.kind;
    switch (kind) {
      case PartyKind.customer:
        await ensureCustomersGlobalIdSchema(db);
      case PartyKind.supplier:
        await _dbHelper.ensureSuppliersGlobalIdSchema(db);
      case PartyKind.vehicle:
        await VehicleRegistry.ensureSchema(db);
    }
    final batchId = await ImportStagingStore.createBatch(
      db,
      tenantId: tenantId,
      entity: kind.entity,
      fileName: fileName,
      sourceKind: sourceKind,
      sheet: preview.table.name,
      actor: actor,
      policy: preview.policy.toJson(),
    );
    final note = 'رصيد افتتاحي — استيراد $batchId';
    final rows = preview.rows;
    var inserted = 0, updated = 0, unchanged = 0, notImported = 0;
    var balFils = 0, balCount = 0;
    final failures = <ImportCommitFailure>[];
    var done = 0;
    onProgress?.call(0, rows.length);

    try {
      for (var start = 0; start < rows.length; start += chunk) {
        final end = start + chunk > rows.length ? rows.length : start + chunk;
        final part = rows.sublist(start, end);
        var pIns = 0, pUpd = 0, pUnch = 0, pNot = 0, pBal = 0, pBalN = 0;
        final pFail = <ImportCommitFailure>[];
        await db.transaction((txn) async {
          for (final r in part) {
            Future<void> log(
              String action, {
              String? reason,
              int? id,
              String? gid,
              Map<String, Object?>? before,
              Map<String, Object?>? after,
            }) => txn.insert(ImportStagingStore.rows, {
              'batch_id': batchId,
              'source_row': r.sourceRow,
              'action': action,
              'reason': reason,
              'warnings': r.warnings.isEmpty ? null : r.warnings.join('\n'),
              'raw_json': jsonEncode(r.raw),
              'product_id': id,
              'product_gid': gid,
              'before_json': before == null ? null : jsonEncode(before),
              'after_json': after == null ? null : jsonEncode(after),
              'qty_delta': 0,
            });

            switch (r.action) {
              case PreviewAction.reject:
                pNot++;
                await log('reject', reason: r.reasonAr);
                continue;
              case PreviewAction.skip:
                pNot++;
                await log('skip');
                continue;
              case PreviewAction.unchanged:
                if (!r.addBalance) {
                  pUnch++;
                  await log('unchanged', id: r.existingId);
                  continue;
                }
              case PreviewAction.insert:
              case PreviewAction.update:
                break;
            }

            await txn.execute('SAVEPOINT party_row');
            try {
              final w = switch (kind) {
                PartyKind.customer => await _writeCustomer(
                  txn,
                  r,
                  tenantId,
                  actor,
                ),
                PartyKind.supplier => await _writeSupplier(
                  txn,
                  r,
                  tenantId,
                  actor,
                  note,
                ),
                PartyKind.vehicle => await writeImportedVehicle(
                  txn,
                  r as VehicleRow,
                  tenantId,
                ),
              };
              await txn.execute('RELEASE SAVEPOINT party_row');
              await log(
                r.action == PreviewAction.insert ? 'insert' : 'update',
                id: w.id,
                gid: w.gid,
                before: w.before,
                after: w.after,
              );
              if (r.action == PreviewAction.insert) {
                pIns++;
              } else {
                pUpd++;
              }
              if (w.balanceFils > 0) {
                pBal += w.balanceFils;
                pBalN++;
              }
            } catch (e) {
              await txn.execute('ROLLBACK TO SAVEPOINT party_row');
              await txn.execute('RELEASE SAVEPOINT party_row');
              pNot++;
              final why = _friendly(e);
              pFail.add(ImportCommitFailure(r.sourceRow, r.name, why));
              await log('failed', reason: why);
            }
          }
        });
        inserted += pIns;
        updated += pUpd;
        unchanged += pUnch;
        notImported += pNot;
        balFils += pBal;
        balCount += pBalN;
        failures.addAll(pFail);
        done = end;
        onProgress?.call(done, rows.length);
      }
    } catch (e) {
      await db.update(
        ImportStagingStore.batches,
        {'status': 'stopped'},
        where: 'id = ?',
        whereArgs: [batchId],
      );
      rethrow;
    }

    await ImportStagingStore.finishBatch(
      db,
      batchId,
      summary: {
        'inserted': inserted,
        'updated': updated,
        'unchanged': unchanged,
        'notImported': notImported,
        'balanceFils': balFils,
        'balanceCount': balCount,
      },
    );
    CloudSyncService.instance.scheduleSyncSoon();
    OwnerCommandCenterRefreshBridge.instance.invalidateSections([
      OwnerSectionIds.debts,
    ]);
    return PartyCommitResult(
      batchId: batchId,
      kind: kind,
      inserted: inserted,
      updated: updated,
      unchanged: unchanged,
      notImported: notImported,
      balanceFils: balFils,
      balanceCount: balCount,
      failures: failures,
      elapsed: sw.elapsed,
    );
  }

  static String _friendly(Object e) {
    final s = e.toString();
    if (s.contains('UNIQUE')) return 'مكرر في نابو';
    return 'تعذّر الحفظ';
  }

  Future<
    ({
      int id,
      String gid,
      Map<String, Object?>? before,
      Map<String, Object?> after,
      int balanceFils,
    })
  >
  _writeCustomer(
    DatabaseExecutor txn,
    PartyRow r,
    int tenantId,
    String? actor,
  ) async {
    final now = DateTime.now().toIso8601String();
    late int id;
    late String gid;
    late String name;
    Map<String, Object?>? before;
    final after = <String, Object?>{};
    if (r.action == PreviewAction.insert) {
      gid = const Uuid().v4();
      name = r.name;
      final payload = <String, Object?>{
        'global_id': gid,
        'tenantId': tenantId,
        'name': r.name,
        'phone': r.phone,
        'email': null,
        'address': r.address,
        'notes': r.notes,
        'balance': 0,
        'loyaltyPoints': 0,
        'priceListId': null,
        'createdAt': now,
        'updatedAt': now,
      };
      id = await txn.insert('customers', payload);
      if (r.phone2 != null) {
        await txn.insert('customer_extra_phones', {
          'customerId': id,
          'phone': r.phone2,
          'sortOrder': 0,
          'createdAt': now,
        });
      }
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'customer',
        globalId: gid,
        operation: 'INSERT',
        payload: payload,
      );
    } else {
      id = r.existingId!;
      final cur = await txn.query(
        'customers',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (cur.isEmpty) throw StateError('الزبون لم يعد موجوداً');
      final row = Map<String, Object?>.from(cur.first);
      name = (row['name'] ?? r.name).toString();
      gid = (row['global_id'] as String?)?.trim() ?? '';
      if (r.fill.isNotEmpty) {
        before = {for (final k in r.fill.keys) k: row[k]};
        final upd = <String, Object?>{...r.fill, 'updatedAt': now};
        if (gid.isEmpty) {
          gid = const Uuid().v4();
          upd['global_id'] = gid;
        }
        await txn.update('customers', upd, where: 'id = ?', whereArgs: [id]);
        after.addAll(r.fill);
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'customer',
          globalId: gid,
          operation: 'UPDATE',
          payload: {...row, ...upd},
        );
      }
    }
    var bal = 0;
    if (r.addBalance && r.balanceFils > 0) {
      final inv = await _dbHelper.insertOpeningDebtIn(
        txn,
        tenantId,
        customerId: id,
        customerName: name,
        amountFils: r.balanceFils,
        date: r.balanceDate ?? DateTime.now(),
        actor: actor,
      );
      after['debtInvoiceId'] = inv.id;
      after['debtGid'] = inv.globalId;
      bal = r.balanceFils;
    }
    return (id: id, gid: gid, before: before, after: after, balanceFils: bal);
  }

  Future<
    ({
      int id,
      String gid,
      Map<String, Object?>? before,
      Map<String, Object?> after,
      int balanceFils,
    })
  >
  _writeSupplier(
    DatabaseExecutor txn,
    PartyRow r,
    int tenantId,
    String? actor,
    String note,
  ) async {
    final now = DateTime.now().toUtc().toIso8601String();
    late int id;
    late String gid;
    Map<String, Object?>? before;
    final after = <String, Object?>{};
    if (r.action == PreviewAction.insert) {
      gid = const Uuid().v4();
      final payload = <String, Object?>{
        'global_id': gid,
        'tenantId': tenantId,
        'name': r.name,
        'phone': r.phone,
        'notes': r.notes,
        'isActive': 1,
        'createdAt': now,
        'updatedAt': now,
      };
      id = await txn.insert('suppliers', payload);
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'supplier',
        globalId: gid,
        operation: 'INSERT',
        payload: payload,
      );
    } else {
      id = r.existingId!;
      final cur = await txn.query(
        'suppliers',
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
        limit: 1,
      );
      if (cur.isEmpty) throw StateError('المورد لم يعد موجوداً');
      final row = Map<String, Object?>.from(cur.first);
      gid = (row['global_id'] as String?)?.trim() ?? '';
      if (r.fill.isNotEmpty) {
        before = {for (final k in r.fill.keys) k: row[k]};
        final upd = <String, Object?>{...r.fill, 'updatedAt': now};
        if (gid.isEmpty) {
          gid = const Uuid().v4();
          upd['global_id'] = gid;
        }
        await txn.update(
          'suppliers',
          upd,
          where: 'id = ? AND tenantId = ?',
          whereArgs: [id, tenantId],
        );
        after.addAll(r.fill);
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'supplier',
          globalId: gid,
          operation: 'UPDATE',
          payload: {...row, ...upd},
        );
      }
    }
    var bal = 0;
    if (r.addBalance && r.balanceFils > 0) {
      final billGid = const Uuid().v4();
      final billId = await txn.insert('supplier_bills', {
        'tenantId': tenantId,
        'global_id': billGid,
        'supplier_global_id': gid,
        'supplierId': id,
        'theirBillDate': (r.balanceDate ?? DateTime.now()).toIso8601String(),
        'amount': r.balanceFils / 1000.0,
        'note': note,
        'createdAt': now,
        'updatedAt': now,
        'createdByUserName': actor,
        'linkedStockVoucherId': null,
      });
      after['billId'] = billId;
      after['billGid'] = billGid;
      bal = r.balanceFils;
    }
    return (id: id, gid: gid, before: before, after: after, balanceFils: bal);
  }

  // ─── التراجع ────────────────────────────────────────────────────────────

  /// يتراجع عن دفعة زبائن/موردين. ما تغيّر بعد الاستيراد يبقى ويُقال لماذا:
  /// دين سُدّد منه شيء، زبون له فواتير أخرى، مورد له قوائم أو دفعات.
  Future<PartyUndoResult> undo(int batchId, {required int tenantId}) async {
    final db = await _dbHelper.database;
    final batch = await ImportStagingStore.batch(db, batchId);
    if (batch == null) throw const ImportUndoException('الدفعة غير موجودة.');
    final block = ImportUndo.blockReason(batch);
    if (block != null) throw ImportUndoException(block);
    final kind = PartyKind.values.byName(batch['entity'] as String);
    final rows = await db.query(
      ImportStagingStore.rows,
      where:
          "batch_id = ? AND action IN ('insert','update') "
          'AND undo_status IS NULL',
      whereArgs: [batchId],
      orderBy: 'id DESC',
    );
    var removed = 0, restored = 0, balances = 0;
    final kept = <UndoKept>[];
    await db.transaction((txn) async {
      for (final s in rows) {
        final rowId = s['id'] as int;
        final id = (s['product_id'] as num?)?.toInt();
        final after = s['after_json'] == null
            ? <String, Object?>{}
            : Map<String, Object?>.from(
                jsonDecode(s['after_json'] as String) as Map,
              );
        final before = s['before_json'] == null
            ? null
            : Map<String, Object?>.from(
                jsonDecode(s['before_json'] as String) as Map,
              );
        final raw = (jsonDecode((s['raw_json'] ?? '[]') as String) as List);
        final label = raw.whereType<String>().firstWhere(
          (v) => v.trim().isNotEmpty,
          orElse: () => '',
        );
        Future<void> mark(String status, [String? reason]) => txn.update(
          ImportStagingStore.rows,
          {'undo_status': status, 'undo_reason': reason},
          where: 'id = ?',
          whereArgs: [rowId],
        );
        if (id == null) {
          await mark('kept', 'بلا رقم');
          continue;
        }
        final r = switch (kind) {
          PartyKind.customer => await _undoCustomer(
            txn,
            tenantId,
            id,
            s['action'] as String,
            before,
            after,
          ),
          PartyKind.supplier => await _undoSupplier(
            txn,
            tenantId,
            id,
            s['action'] as String,
            before,
            after,
          ),
          PartyKind.vehicle => await undoImportedVehicle(
            txn,
            tenantId,
            id,
            s['action'] as String,
            before,
            after,
          ),
        };
        if (r.keptReason != null) {
          kept.add(UndoKept(s['source_row'] as int, label, r.keptReason!));
          await mark('kept', r.keptReason);
        } else {
          await mark('undone');
        }
        if (r.removed) removed++;
        if (r.restored) restored++;
        if (r.balanceRemoved) balances++;
      }
      await txn.update(
        ImportStagingStore.batches,
        {
          'status': kept.isEmpty ? 'undone' : 'partially_undone',
          'undone_at': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [batchId],
      );
    });
    CloudSyncService.instance.scheduleSyncSoon();
    OwnerCommandCenterRefreshBridge.instance.invalidateSections([
      OwnerSectionIds.debts,
    ]);
    return PartyUndoResult(
      removed: removed,
      restored: restored,
      balancesRemoved: balances,
      kept: kept,
    );
  }

  Future<
    ({bool removed, bool restored, bool balanceRemoved, String? keptReason})
  >
  _undoCustomer(
    DatabaseExecutor txn,
    int tenantId,
    int id,
    String action,
    Map<String, Object?>? before,
    Map<String, Object?> after,
  ) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    var balanceRemoved = false;
    final debtId = (after['debtInvoiceId'] as num?)?.toInt();
    if (debtId != null) {
      final inv = await txn.query(
        'invoices',
        columns: ['advancePaymentFils', 'advancePayment', 'deleted_at'],
        where: 'id = ? AND tenantId = ?',
        whereArgs: [debtId, tenantId],
        limit: 1,
      );
      if (inv.isNotEmpty && inv.first['deleted_at'] == null) {
        final paidFils =
            (inv.first['advancePaymentFils'] as num?)?.toInt() ??
            (((inv.first['advancePayment'] as num?)?.toDouble() ?? 0) * 1000)
                .round();
        if (paidFils > 0) {
          return (
            removed: false,
            restored: false,
            balanceRemoved: false,
            keptReason: 'سُدّد من دينه بعد الاستيراد',
          );
        }
        await txn.update(
          'invoices',
          {'deleted_at': nowIso, 'updatedAt': nowIso},
          where: 'id = ? AND tenantId = ?',
          whereArgs: [debtId, tenantId],
        );
        balanceRemoved = true;
      }
    }
    if (action == 'insert') {
      final other = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM invoices WHERE customerId = ? AND tenantId = ? '
        'AND deleted_at IS NULL',
        [id, tenantId],
      );
      if (((other.first['c'] as num?)?.toInt() ?? 0) > 0) {
        return (
          removed: false,
          restored: false,
          balanceRemoved: balanceRemoved,
          keptReason: 'له فواتير بعد الاستيراد',
        );
      }
      final cur = await txn.query(
        'customers',
        columns: ['global_id'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (cur.isEmpty) {
        return (
          removed: false,
          restored: false,
          balanceRemoved: balanceRemoved,
          keptReason: null,
        );
      }
      final gid = (cur.first['global_id'] as String?) ?? '';
      await txn.delete(
        'customer_extra_phones',
        where: 'customerId = ?',
        whereArgs: [id],
      );
      await txn.delete('customers', where: 'id = ?', whereArgs: [id]);
      if (gid.isNotEmpty) {
        if (SyncSafety.enabled) {
          await SyncTombstones.record(txn, 'customers', gid);
        }
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'customer',
          globalId: gid,
          operation: 'DELETE',
          payload: {'updatedAt': DateTime.now().toIso8601String()},
        );
      }
      return (
        removed: true,
        restored: false,
        balanceRemoved: balanceRemoved,
        keptReason: null,
      );
    }
    // موجود: تُرجع الحقول التي ملأها الاستيراد إن لم يغيّرها أحد بعده.
    var restored = false;
    if (before != null && before.isNotEmpty) {
      final cur = await txn.query(
        'customers',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (cur.isNotEmpty) {
        final row = cur.first;
        final back = <String, Object?>{};
        for (final e in before.entries) {
          if (row[e.key]?.toString() == after[e.key]?.toString()) {
            back[e.key] = e.value;
          }
        }
        if (back.isNotEmpty) {
          back['updatedAt'] = DateTime.now().toIso8601String();
          await txn.update('customers', back, where: 'id = ?', whereArgs: [id]);
          final gid = (row['global_id'] as String?) ?? '';
          if (gid.isNotEmpty) {
            await SyncQueueService.instance.enqueueMutation(
              txn,
              entityType: 'customer',
              globalId: gid,
              operation: 'UPDATE',
              payload: {...row, ...back},
            );
          }
          restored = true;
        }
      }
    }
    return (
      removed: false,
      restored: restored,
      balanceRemoved: balanceRemoved,
      keptReason: null,
    );
  }

  Future<
    ({bool removed, bool restored, bool balanceRemoved, String? keptReason})
  >
  _undoSupplier(
    DatabaseExecutor txn,
    int tenantId,
    int id,
    String action,
    Map<String, Object?>? before,
    Map<String, Object?> after,
  ) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    var balanceRemoved = false;
    final billId = (after['billId'] as num?)?.toInt();
    if (billId != null) {
      // الحذف الكامل لا يصل للأجهزة الأخرى في هذا الجدول، فتُصفَّر القائمة
      // وتبقى بملاحظة: أثرها على المستحق صفر، وتتزامن كأي تعديل.
      final n = await txn.update(
        'supplier_bills',
        {'amount': 0, 'note': 'أُلغيت — تراجع عن استيراد', 'updatedAt': nowIso},
        where: 'id = ? AND tenantId = ?',
        whereArgs: [billId, tenantId],
      );
      balanceRemoved = n > 0;
    }
    if (action == 'insert') {
      final bills = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM supplier_bills WHERE supplierId = ? AND tenantId = ? '
        'AND amount > 0',
        [id, tenantId],
      );
      final pays = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM supplier_payouts WHERE supplierId = ? AND tenantId = ? '
        'AND voidedAt IS NULL',
        [id, tenantId],
      );
      final busy =
          ((bills.first['c'] as num?)?.toInt() ?? 0) +
          ((pays.first['c'] as num?)?.toInt() ?? 0);
      if (busy > 0) {
        return (
          removed: false,
          restored: false,
          balanceRemoved: balanceRemoved,
          keptReason: 'له قوائم أو دفعات بعد الاستيراد',
        );
      }
      final cur = await txn.query(
        'suppliers',
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
        limit: 1,
      );
      if (cur.isEmpty) {
        return (
          removed: false,
          restored: false,
          balanceRemoved: balanceRemoved,
          keptReason: null,
        );
      }
      final upd = {'isActive': 0, 'updatedAt': nowIso};
      await txn.update(
        'suppliers',
        upd,
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
      );
      final gid = (cur.first['global_id'] as String?) ?? '';
      if (gid.isNotEmpty) {
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'supplier',
          globalId: gid,
          operation: 'UPDATE',
          payload: {...cur.first, ...upd},
        );
      }
      return (
        removed: true,
        restored: false,
        balanceRemoved: balanceRemoved,
        keptReason: null,
      );
    }
    var restored = false;
    if (before != null && before.isNotEmpty) {
      final cur = await txn.query(
        'suppliers',
        where: 'id = ? AND tenantId = ?',
        whereArgs: [id, tenantId],
        limit: 1,
      );
      if (cur.isNotEmpty) {
        final row = cur.first;
        final back = <String, Object?>{};
        for (final e in before.entries) {
          if (row[e.key]?.toString() == after[e.key]?.toString()) {
            back[e.key] = e.value;
          }
        }
        if (back.isNotEmpty) {
          back['updatedAt'] = nowIso;
          await txn.update(
            'suppliers',
            back,
            where: 'id = ? AND tenantId = ?',
            whereArgs: [id, tenantId],
          );
          final gid = (row['global_id'] as String?) ?? '';
          if (gid.isNotEmpty) {
            await SyncQueueService.instance.enqueueMutation(
              txn,
              entityType: 'supplier',
              globalId: gid,
              operation: 'UPDATE',
              payload: {...row, ...back},
            );
          }
          restored = true;
        }
      }
    }
    return (
      removed: false,
      restored: restored,
      balanceRemoved: balanceRemoved,
      keptReason: null,
    );
  }
}
