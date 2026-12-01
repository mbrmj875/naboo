// خطة الاستيراد، المرحلة 3: معاينة ملف الزبائن أو الموردين قبل الحفظ.
//
// لا تكتب شيئاً. كل سطر: جديد، أو موجود (تُملأ حقوله الفارغة فقط)، أو بلا
// تغيير، أو مرفوض بسبب واضح. الرصيد يصير ديناً افتتاحياً للزبون أو قائمة
// افتتاحية للمورد.

import 'package:sqflite/sqflite.dart';

import '../../utils/arabic_search_match.dart';
import '../../utils/customer_validation.dart';
import '../normalizers/numbers.dart';
import '../product_preview.dart' show PreviewAction;
import '../raw_table.dart';
import 'party_mapper.dart';
import 'party_schema.dart';

class PartyPolicy {
  const PartyPolicy({this.debtForExisting = false, this.usdRate});

  /// إضافة رصيد الملف لزبون/مورد موجود أصلاً. مطفأ افتراضياً: قد يكون
  /// دينه مسجلاً في نابو من قبل فيتضاعف.
  final bool debtForExisting;

  /// دينار لكل دولار، لأرصدة مكتوبة بالدولار. null = تُرفض.
  final double? usdRate;

  Map<String, Object?> toJson() => {
    'debtForExisting': debtForExisting,
    'usdRate': usdRate,
  };

  PartyPolicy copyWith({bool? debtForExisting, double? usdRate}) => PartyPolicy(
    debtForExisting: debtForExisting ?? this.debtForExisting,
    usdRate: usdRate ?? this.usdRate,
  );
}

/// سطر معاين.
class PartyRow {
  PartyRow({
    required this.sourceRow,
    required this.raw,
    required this.action,
    this.reasonAr,
    this.name = '',
    this.phone,
    this.phone2,
    this.address,
    this.notes,
    this.balanceFils = 0,
    this.balanceDate,
    this.existingId,
    this.existingName,
    this.fill = const {},
    this.addBalance = false,
    List<String>? warnings,
  }) : warnings = warnings ?? [];

  final int sourceRow;
  final List<String?> raw;
  PreviewAction action;

  /// سبب الرفض، أو null.
  String? reasonAr;
  final String name;
  final String? phone;
  final String? phone2;
  final String? address;
  final String? notes;

  /// الرصيد بالفلس بعد التحويل (موجب فقط يُسجَّل).
  final int balanceFils;
  final DateTime? balanceDate;

  final int? existingId;
  final String? existingName;

  /// حقول فارغة عند الموجود تُملأ من الملف.
  final Map<String, String> fill;

  /// هل يُسجَّل الرصيد عند الحفظ.
  bool addBalance;
  final List<String> warnings;
}

class PartyPreview {
  PartyPreview({
    required this.kind,
    required this.table,
    required this.mapping,
    required this.policy,
    required this.rows,
  });

  final PartyKind kind;
  final RawTable table;
  final PartyMapping mapping;
  final PartyPolicy policy;
  final List<PartyRow> rows;

  int count(PreviewAction a) => rows.where((r) => r.action == a).length;

  /// مجموع الأرصدة التي ستُسجَّل، بالفلس.
  int get balanceFilsToAdd => rows
      .where(
        (r) =>
            r.addBalance &&
            (r.action == PreviewAction.insert ||
                r.action == PreviewAction.update ||
                r.action == PreviewAction.unchanged),
      )
      .fold(0, (s, r) => s + r.balanceFils);

  int get balanceRows => rows
      .where(
        (r) =>
            r.addBalance &&
            r.action != PreviewAction.reject &&
            r.action != PreviewAction.skip,
      )
      .length;
}

class _Existing {
  _Existing(this.id, this.name, this.phone, this.address, this.notes);

  final int id;
  final String name;
  final String? phone;
  final String? address;
  final String? notes;
}

class PartyPreviewBuilder {
  PartyPreviewBuilder._();

  static Future<PartyPreview> build({
    required DatabaseExecutor db,
    required PartyKind kind,
    required RawTable table,
    required PartyMapping mapping,
    required int tenantId,
    PartyPolicy policy = const PartyPolicy(),
  }) async {
    assert(kind != PartyKind.vehicle, 'السيارات لها معاينتها');
    final isCustomer = kind == PartyKind.customer;
    final existing = await _loadExisting(db, kind, tenantId);
    final byPhone = <String, _Existing>{};
    final byName = <String, List<_Existing>>{};
    for (final e in existing) {
      final k = CustomerValidation.phoneMatchKey(e.phone);
      if (k != null && k.isNotEmpty) byPhone.putIfAbsent(k, () => e);
      byName.putIfAbsent(_nameKey(e.name), () => []).add(e);
    }
    if (isCustomer) {
      // الهواتف الإضافية للزبائن تُطابق أيضاً.
      final extra = await db.rawQuery(
        'SELECT x.customerId AS id, x.phone AS phone FROM customer_extra_phones x '
        'JOIN customers c ON c.id = x.customerId WHERE c.tenantId = ?',
        [tenantId],
      );
      final byId = {for (final e in existing) e.id: e};
      for (final r in extra) {
        final e = byId[(r['id'] as num?)?.toInt()];
        final k = CustomerValidation.phoneMatchKey(r['phone']?.toString());
        if (e != null && k != null && k.isNotEmpty) {
          byPhone.putIfAbsent(k, () => e);
        }
      }
    }

    String? cell(RawRow r, PartyField f) {
      final c = mapping.columnOf(f);
      if (c == null) return null;
      final v = r.cell(c)?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    final rows = <PartyRow>[];
    final seenPhone = <String, int>{};
    final seenName = <String, int>{};
    for (final r in table.rows) {
      PartyRow reject(String why, {String name = ''}) => PartyRow(
        sourceRow: r.sourceRow,
        raw: r.cells,
        action: PreviewAction.reject,
        reasonAr: why,
        name: name,
      );

      final name = (cell(r, PartyField.name) ?? '').replaceAll(
        RegExp(r'\s+'),
        ' ',
      );
      if (name.isEmpty) {
        rows.add(reject('بلا اسم'));
        continue;
      }
      if (_isTotalRow(name)) {
        rows.add(reject('سطر مجموع، ليس ${kind.singularAr}', name: name));
        continue;
      }
      final warnings = <String>[];

      String? phone = cell(r, PartyField.phone);
      String? phone2 = cell(r, PartyField.phone2);
      String? cleanPhone(String? p) {
        if (p == null) return null;
        final e164 = CustomerValidation.toE164IraqMobile(p);
        if (e164 == null) {
          warnings.add('الهاتف «$p» غير مفهوم، حُفظ كما هو');
          return p;
        }
        return CustomerValidation.coerceIraqiMobileDigits(e164);
      }

      phone = cleanPhone(phone);
      phone2 = cleanPhone(phone2);
      if (phone2 != null && phone2 == phone) phone2 = null;

      // الرصيد.
      var balanceFils = 0;
      final rawBal = cell(r, PartyField.balance);
      if (rawBal != null) {
        final currency = (cell(r, PartyField.currency) ?? '').toLowerCase();
        final usd =
            _isUsd(rawBal) ||
            currency.contains('دولار') ||
            currency.contains('usd') ||
            currency.contains(r'$');
        final p = parseImportNumber(
          usd ? _stripUsd(rawBal) : rawBal,
          kind: NumberKind.money,
        );
        if (p.value == null) {
          rows.add(
            reject(p.problem ?? 'الرصيد «$rawBal» غير مفهوم', name: name),
          );
          continue;
        }
        var v = p.value!;
        if (usd) {
          final rate = policy.usdRate;
          if (rate == null || rate <= 0) {
            rows.add(
              reject('الرصيد بالدولار — اكتب سعر الصرف أولاً', name: name),
            );
            continue;
          }
          v = v * rate;
          warnings.add('حُوّل من ${_fmt(p.value!)} دولار');
        }
        if (p.ambiguous) warnings.add('الرصيد «$rawBal» قُرئ ${_fmt(v)}');
        if (v < 0) {
          warnings.add(
            isCustomer
                ? 'رصيد سالب (له عندك) — لم يُسجَّل، سجّله يدوياً'
                : 'رصيد سالب (له عليك) — لم يُسجَّل، سجّله يدوياً',
          );
          v = 0;
        }
        balanceFils = (v * 1000).round();
      }

      final rawDate = cell(r, PartyField.date);
      DateTime? date;
      if (rawDate != null) {
        date = parseImportDate(rawDate);
        if (date == null)
          warnings.add('التاريخ «$rawDate» غير مفهوم، أُخذ اليوم');
      }

      // تكرار داخل الملف.
      final phoneKey = CustomerValidation.phoneMatchKey(phone);
      final nameKey = _nameKey(name);
      if (phoneKey != null && phoneKey.isNotEmpty) {
        final first = seenPhone[phoneKey];
        if (first != null) {
          rows.add(
            reject('مكرر في الملف (الهاتف نفسه في السطر $first)', name: name),
          );
          continue;
        }
      }
      final firstName = seenName[nameKey];
      if (firstName != null && (phoneKey == null || phoneKey.isEmpty)) {
        rows.add(
          reject('مكرر في الملف (الاسم نفسه في السطر $firstName)', name: name),
        );
        continue;
      }
      if (phoneKey != null && phoneKey.isNotEmpty) {
        seenPhone[phoneKey] = r.sourceRow;
      }
      seenName.putIfAbsent(nameKey, () => r.sourceRow);

      // المطابقة: الهاتف أولاً، ثم الاسم إن كان فريداً.
      _Existing? match;
      if (phoneKey != null && phoneKey.isNotEmpty) match = byPhone[phoneKey];
      if (match == null) {
        final same = byName[nameKey];
        if (same != null && same.length == 1) {
          final e = same.single;
          final ek = CustomerValidation.phoneMatchKey(e.phone);
          final conflict =
              ek != null &&
              ek.isNotEmpty &&
              phoneKey != null &&
              phoneKey.isNotEmpty &&
              ek != phoneKey;
          if (!conflict) match = e;
        } else if (same != null && same.length > 1) {
          warnings.add(
            'في نابو أكثر من ${kind.singularAr} بهذا الاسم — أُضيف جديداً',
          );
        }
      }

      final address = isCustomer ? cell(r, PartyField.address) : null;
      final notes = cell(r, PartyField.notes);

      if (match == null) {
        if (phone2 != null &&
            byPhone[CustomerValidation.phoneMatchKey(phone2)] != null) {
          warnings.add('الهاتف الثاني لزبون آخر — لم يُحفظ');
          phone2 = null;
        }
        rows.add(
          PartyRow(
            sourceRow: r.sourceRow,
            raw: r.cells,
            action: PreviewAction.insert,
            name: name,
            phone: phone,
            phone2: isCustomer ? phone2 : null,
            address: address,
            notes: notes,
            balanceFils: balanceFils,
            balanceDate: date,
            addBalance: balanceFils > 0,
            warnings: warnings,
          ),
        );
        continue;
      }

      final fill = <String, String>{};
      if ((match.phone ?? '').trim().isEmpty && phone != null) {
        fill['phone'] = phone;
      }
      if (isCustomer &&
          (match.address ?? '').trim().isEmpty &&
          address != null) {
        fill['address'] = address;
      }
      if ((match.notes ?? '').trim().isEmpty && notes != null) {
        fill['notes'] = notes;
      }
      final addBalance = balanceFils > 0 && policy.debtForExisting;
      if (balanceFils > 0 && !policy.debtForExisting) {
        warnings.add(
          'موجود — رصيده في الملف لم يُضف (فعّل «أضف الرصيد للموجودين»)',
        );
      }
      rows.add(
        PartyRow(
          sourceRow: r.sourceRow,
          raw: r.cells,
          action: fill.isEmpty && !addBalance
              ? PreviewAction.unchanged
              : PreviewAction.update,
          name: name,
          phone: phone,
          address: address,
          notes: notes,
          balanceFils: balanceFils,
          balanceDate: date,
          existingId: match.id,
          existingName: match.name,
          fill: fill,
          addBalance: addBalance,
          warnings: warnings,
        ),
      );
    }
    return PartyPreview(
      kind: kind,
      table: table,
      mapping: mapping,
      policy: policy,
      rows: rows,
    );
  }

  static Future<List<_Existing>> _loadExisting(
    DatabaseExecutor db,
    PartyKind kind,
    int tenantId,
  ) async {
    if (kind == PartyKind.customer) {
      final r = await db.query(
        'customers',
        columns: ['id', 'name', 'phone', 'address', 'notes'],
        where: 'tenantId = ?',
        whereArgs: [tenantId],
      );
      return [
        for (final m in r)
          _Existing(
            (m['id'] as num).toInt(),
            (m['name'] ?? '').toString(),
            m['phone'] as String?,
            m['address'] as String?,
            m['notes'] as String?,
          ),
      ];
    }
    final r = await db.query(
      'suppliers',
      columns: ['id', 'name', 'phone', 'notes'],
      where: 'tenantId = ? AND IFNULL(isActive, 1) = 1',
      whereArgs: [tenantId],
    );
    return [
      for (final m in r)
        _Existing(
          (m['id'] as num).toInt(),
          (m['name'] ?? '').toString(),
          m['phone'] as String?,
          null,
          m['notes'] as String?,
        ),
    ];
  }

  static String _nameKey(String s) => normalizeArabicSearchText(s);

  static final _totals = {
    for (final w in const [
      'المجموع',
      'مجموع',
      'المجموع الكلي',
      'الاجمالي',
      'الإجمالي',
      'اجمالي',
      'total',
      'grand total',
    ])
      normalizeArabicSearchText(w),
  };

  static bool _isTotalRow(String name) =>
      _totals.contains(normalizeArabicSearchText(name));

  static bool _isUsd(String s) {
    final l = s.toLowerCase();
    return l.contains(r'$') || l.contains('دولار') || l.contains('usd');
  }

  static String _stripUsd(String s) => s
      .replaceAll(r'$', '')
      .replaceAll(RegExp('دولار', caseSensitive: false), '')
      .replaceAll(RegExp('usd', caseSensitive: false), '')
      .trim();

  static String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
}

/// يقرأ «2025-03-15» و«15/3/2025» و«15-03-2025» ورقم تاريخ إكسل (45000).
DateTime? parseImportDate(String raw) {
  final s = raw.trim().replaceAllMapped(
    RegExp('[٠-٩]'),
    (m) => '${m[0]!.codeUnitAt(0) - 0x0660}',
  );
  if (s.isEmpty) return null;
  final iso = DateTime.tryParse(s);
  if (iso != null) return iso;
  final m = RegExp(r'^(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{2,4})').firstMatch(s);
  if (m != null) {
    final d = int.parse(m[1]!);
    final mo = int.parse(m[2]!);
    var y = int.parse(m[3]!);
    if (y < 100) y += 2000;
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return DateTime(y, mo, d);
    return null;
  }
  final ymd = RegExp(r'^(\d{4})[/.](\d{1,2})[/.](\d{1,2})').firstMatch(s);
  if (ymd != null) {
    return DateTime(int.parse(ymd[1]!), int.parse(ymd[2]!), int.parse(ymd[3]!));
  }
  final serial = double.tryParse(s);
  if (serial != null && serial > 20000 && serial < 80000) {
    return DateTime(1899, 12, 30).add(Duration(days: serial.floor()));
  }
  return null;
}
