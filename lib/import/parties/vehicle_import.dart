// خطة الاستيراد، م3-د: استيراد السيارات (لمحلات تبديل الدهن).
//
// السيارة تُعرف بلوحتها: معرّفها `veh-<محل>-<مفتاح اللوحة>` مثل السيارة التي
// تُسجَّل من البطاقة، فلا تتكرر. تُعلَّم `source = import` فلا تحذفها إعادة
// حساب السيارات وهي بلا بطاقة، وتتزامن كأي جدول. صاحبها يُربط بزبون موجود
// بهاتفه، وإلا يبقى اسمه وهاتفه على السيارة.

import 'package:sqflite/sqflite.dart';

import '../../utils/customer_validation.dart';
import '../../verticals/oil_change/services/vehicle_registry.dart';
import '../../verticals/oil_change/utils/iraq_plate.dart';
import '../../verticals/oil_change/utils/oil_change_lookup_normalize.dart';
import '../normalizers/numbers.dart';
import '../product_preview.dart' show PreviewAction;
import '../raw_table.dart';
import 'party_mapper.dart';
import 'party_preview.dart';
import 'party_schema.dart';

/// سطر سيارة. [name] = اللوحة كما كُتبت (للعرض)، [phone] = هاتف صاحبها.
class VehicleRow extends PartyRow {
  VehicleRow({
    required super.sourceRow,
    required super.raw,
    required super.action,
    super.reasonAr,
    super.name,
    super.phone,
    super.existingId,
    super.existingName,
    super.fill,
    super.balanceDate,
    super.warnings,
    this.plateKey = '',
    this.carName,
    this.model,
    this.engineSize,
    this.odometer,
    this.ownerName,
    this.ownerCustomerId,
    this.ownerCustomerGid,
    this.revive = false,
  });

  final String plateKey;
  final String? carName;
  final String? model;
  final String? engineSize;
  final int? odometer;
  final String? ownerName;
  final int? ownerCustomerId;
  final String? ownerCustomerGid;

  /// سيارة محذوفة بهذه اللوحة تعود.
  final bool revive;
}

class VehiclePreviewBuilder {
  VehiclePreviewBuilder._();

  static Future<PartyPreview> build({
    required DatabaseExecutor db,
    required RawTable table,
    required PartyMapping mapping,
    required int tenantId,
  }) async {
    await VehicleRegistry.ensureSchema(db);
    final existing = <String, Map<String, Object?>>{};
    for (final v in await db.query(
      VehicleRegistry.table,
      where: 'tenantId = ?',
      whereArgs: [tenantId],
    )) {
      existing[(v['plate_key'] ?? '').toString()] = v;
    }
    final byPhone = <String, ({int id, String? gid, String name})>{};
    for (final c in await db.query(
      'customers',
      columns: ['id', 'global_id', 'name', 'phone'],
      where: 'tenantId = ?',
      whereArgs: [tenantId],
    )) {
      final k = CustomerValidation.phoneMatchKey(c['phone']?.toString());
      if (k != null && k.isNotEmpty) {
        byPhone.putIfAbsent(
          k,
          () => (
            id: (c['id'] as num).toInt(),
            gid: c['global_id'] as String?,
            name: (c['name'] ?? '').toString(),
          ),
        );
      }
    }

    String? cell(RawRow r, PartyField f) {
      final c = mapping.columnOf(f);
      if (c == null) return null;
      final v = r.cell(c)?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    final rows = <PartyRow>[];
    final seen = <String, int>{};
    for (final r in table.rows) {
      final plate = (cell(r, PartyField.plate) ?? '').replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      VehicleRow reject(String why) => VehicleRow(
        sourceRow: r.sourceRow,
        raw: r.cells,
        action: PreviewAction.reject,
        reasonAr: why,
        name: plate,
      );
      if (plate.isEmpty) {
        rows.add(reject('بلا رقم لوحة'));
        continue;
      }
      final key = OilChangeLookupNormalize.normalizePlateKey(plate);
      if (key.isEmpty || !RegExp(r'\d').hasMatch(key)) {
        rows.add(reject('رقم اللوحة «$plate» غير مفهوم'));
        continue;
      }
      final first = seen[key];
      if (first != null) {
        rows.add(reject('مكررة في الملف (السطر $first)'));
        continue;
      }
      seen[key] = r.sourceRow;
      final warnings = <String>[];

      int? odo;
      final rawOdo = cell(r, PartyField.odometer);
      if (rawOdo != null) {
        final p = parseImportNumber(rawOdo, kind: NumberKind.quantity);
        final v = p.value;
        if (v == null || v < 0 || v > 3000000) {
          warnings.add('العداد «$rawOdo» غير مفهوم، لم يُحفظ');
        } else {
          odo = v.round();
        }
      }
      DateTime? date;
      final rawDate = cell(r, PartyField.date);
      if (rawDate != null) {
        date = parseImportDate(rawDate);
        if (date == null) warnings.add('التاريخ «$rawDate» غير مفهوم');
      }
      var phone = cell(r, PartyField.phone);
      if (phone != null) {
        final e = CustomerValidation.toE164IraqMobile(phone);
        if (e != null) phone = CustomerValidation.coerceIraqiMobileDigits(e);
      }
      final ownerName = cell(r, PartyField.name);
      final owner = phone == null
          ? null
          : byPhone[CustomerValidation.phoneMatchKey(phone) ?? ''];
      if (owner != null) warnings.add('صاحبها زبونك: ${owner.name}');

      final carName = cell(r, PartyField.carName);
      final model = cell(r, PartyField.carModel);
      final engine = cell(r, PartyField.engineSize);

      final cur = existing[key];
      if (cur == null || cur['deletedAt'] != null) {
        rows.add(
          VehicleRow(
            sourceRow: r.sourceRow,
            raw: r.cells,
            action: PreviewAction.insert,
            name: plate,
            phone: phone,
            balanceDate: date,
            warnings: warnings,
            plateKey: key,
            carName: carName,
            model: model,
            engineSize: engine,
            odometer: odo,
            ownerName: owner?.name ?? ownerName,
            ownerCustomerId: owner?.id,
            ownerCustomerGid: owner?.gid,
            revive: cur != null,
            existingId: cur == null ? null : (cur['id'] as num).toInt(),
          ),
        );
        continue;
      }
      // موجودة: تُملأ الحقول الفارغة فقط.
      final fill = <String, String>{};
      void maybe(String col, Object? v) {
        final now = cur[col];
        if (v == null || (v is String && v.isEmpty)) return;
        if (now == null || now.toString().trim().isEmpty) fill[col] = '$v';
      }

      maybe('name', carName);
      maybe('model', model);
      maybe('engine_size', engine);
      maybe('last_odometer', odo);
      if (cur['customer_id'] == null) {
        maybe('customer_name', owner?.name ?? ownerName);
        maybe('customer_phone', phone);
      }
      rows.add(
        VehicleRow(
          sourceRow: r.sourceRow,
          raw: r.cells,
          action: fill.isEmpty ? PreviewAction.unchanged : PreviewAction.update,
          name: plate,
          phone: phone,
          existingId: (cur['id'] as num).toInt(),
          existingName: (cur['plate_display'] ?? plate).toString(),
          fill: fill,
          warnings: warnings,
          plateKey: key,
          carName: carName,
          model: model,
          engineSize: engine,
          odometer: odo,
          ownerName: ownerName,
        ),
      );
    }
    return PartyPreview(
      kind: PartyKind.vehicle,
      table: table,
      mapping: mapping,
      policy: const PartyPolicy(),
      rows: rows,
    );
  }
}

/// كتابة سطر سيارة داخل معاملة الاستيراد.
Future<
  ({
    int id,
    String gid,
    Map<String, Object?>? before,
    Map<String, Object?> after,
    int balanceFils,
  })
>
writeImportedVehicle(DatabaseExecutor txn, VehicleRow r, int tenantId) async {
  final now = DateTime.now().toUtc().toIso8601String();
  final gid = VehicleRegistry.vehicleGlobalId(tenantId, r.plateKey);
  if (r.action == PreviewAction.insert) {
    final parts = IraqPlate.parse(r.name);
    final values = <String, Object?>{
      'tenantId': tenantId,
      'plate_key': r.plateKey,
      'plate_display': r.name,
      'plate_number': VehicleRegistry.plateNumberIfPlain(parts.number),
      'plate_letter': parts.letter,
      'plate_province': parts.province,
      'name': r.carName,
      'model': r.model,
      'engine_size': r.engineSize,
      'customer_global_id': r.ownerCustomerGid,
      'customer_id': r.ownerCustomerId,
      'customer_name': r.ownerName,
      'customer_phone': r.phone,
      'last_odometer': r.odometer,
      'last_odometer_unit': r.odometer == null ? null : 'km',
      'last_visit_at': r.balanceDate?.toIso8601String(),
      'visits_count': 0,
      'source': VehicleRegistry.sourceImport,
      'deletedAt': null,
      'updatedAt': now,
    };
    if (r.revive) {
      final cur = await txn.query(
        VehicleRegistry.table,
        where: 'global_id = ?',
        whereArgs: [gid],
        limit: 1,
      );
      await txn.update(
        VehicleRegistry.table,
        values,
        where: 'global_id = ?',
        whereArgs: [gid],
      );
      return (
        id: r.existingId!,
        gid: gid,
        before: cur.isEmpty ? null : Map<String, Object?>.from(cur.first),
        after: <String, Object?>{'revived': true},
        balanceFils: 0,
      );
    }
    final id = await txn.insert(VehicleRegistry.table, {
      'global_id': gid,
      ...values,
      'createdAt': now,
    });
    return (
      id: id,
      gid: gid,
      before: null,
      after: <String, Object?>{},
      balanceFils: 0,
    );
  }
  final cur = await txn.query(
    VehicleRegistry.table,
    where: 'id = ?',
    whereArgs: [r.existingId],
    limit: 1,
  );
  if (cur.isEmpty) throw StateError('السيارة لم تعد موجودة');
  final upd = <String, Object?>{
    for (final e in r.fill.entries)
      e.key: e.key == 'last_odometer' ? int.parse(e.value) : e.value,
    'updatedAt': now,
  };
  await txn.update(
    VehicleRegistry.table,
    upd,
    where: 'id = ?',
    whereArgs: [r.existingId],
  );
  return (
    id: r.existingId!,
    gid: (cur.first['global_id'] ?? gid).toString(),
    before: {for (final k in r.fill.keys) k: cur.first[k]},
    after: Map<String, Object?>.from(r.fill),
    balanceFils: 0,
  );
}

/// التراجع عن سطر سيارة.
Future<({bool removed, bool restored, bool balanceRemoved, String? keptReason})>
undoImportedVehicle(
  DatabaseExecutor txn,
  int tenantId,
  int id,
  String action,
  Map<String, Object?>? before,
  Map<String, Object?> after,
) async {
  final now = DateTime.now().toUtc().toIso8601String();
  final cur = await txn.query(
    VehicleRegistry.table,
    where: 'id = ? AND tenantId = ?',
    whereArgs: [id, tenantId],
    limit: 1,
  );
  if (cur.isEmpty) {
    return (
      removed: false,
      restored: false,
      balanceRemoved: false,
      keptReason: null,
    );
  }
  final gid = (cur.first['global_id'] ?? '').toString();
  if (action == 'insert') {
    final orders = await txn.rawQuery(
      'SELECT COUNT(*) AS c FROM service_orders WHERE tenantId = ? '
      'AND vehicle_global_id = ? AND deletedAt IS NULL',
      [tenantId, gid],
    );
    if (((orders.first['c'] as num?)?.toInt() ?? 0) > 0) {
      // لها بطاقات بعد الاستيراد: تبقى، وتصير سيارة عادية.
      await txn.update(
        VehicleRegistry.table,
        {'source': null, 'updatedAt': now},
        where: 'id = ?',
        whereArgs: [id],
      );
      return (
        removed: false,
        restored: false,
        balanceRemoved: false,
        keptReason: 'لها بطاقة بعد الاستيراد',
      );
    }
    if (after['revived'] == true && before != null) {
      await txn.update(
        VehicleRegistry.table,
        {
          ...before..remove('id'),
          'deletedAt': before['deletedAt'] ?? now,
          'updatedAt': now,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
    } else {
      await txn.update(
        VehicleRegistry.table,
        {'deletedAt': now, 'updatedAt': now, 'source': null},
        where: 'id = ?',
        whereArgs: [id],
      );
    }
    return (
      removed: true,
      restored: false,
      balanceRemoved: false,
      keptReason: null,
    );
  }
  final back = <String, Object?>{};
  for (final e in (before ?? const <String, Object?>{}).entries) {
    if (cur.first[e.key]?.toString() == after[e.key]?.toString()) {
      back[e.key] = e.value;
    }
  }
  if (back.isEmpty) {
    return (
      removed: false,
      restored: false,
      balanceRemoved: false,
      keptReason: null,
    );
  }
  await txn.update(
    VehicleRegistry.table,
    {...back, 'updatedAt': now},
    where: 'id = ?',
    whereArgs: [id],
  );
  return (
    removed: false,
    restored: true,
    balanceRemoved: false,
    keptReason: null,
  );
}
