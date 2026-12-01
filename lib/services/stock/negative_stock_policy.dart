import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../../utils/stock_quantity_kind.dart';
import '../app_settings_repository.dart';
import 'stock_engine.dart';

/// و1: البيع بلا رصيد ممنوع افتراضياً (يلغي ق-6).
///
/// قاعدة واحدة للمحل كله تُحفظ في `app_settings` فتُزامَن بين الأجهزة.
/// لا قيمة محفوظة = ممنوع، في المحلات الجديدة والقائمة. يغيّرها المالك وحده.
/// لا استثناء لبيع واحد. الأصناف بلا تتبع مخزون لا تُمنع.
class NegativeStockPolicy {
  NegativeStockPolicy._();

  /// مفتاح جديد عمداً: المفتاح القديم `inv.track.negative_mode` كُتب
  /// «tracked_only» في محلات كثيرة دون أن يختاره أحد.
  static const String key = 'inv.sale.negative_policy';
  static const String block = 'block';
  static const String allow = 'allow';

  /// القيمة الحالية (true = البيع بلا رصيد ممنوع)؛ تتحدّث عند [load] و[set].
  static final ValueNotifier<bool> blocked = ValueNotifier<bool>(true);

  static bool parse(String? raw) => (raw ?? '').trim() != allow;

  static Future<bool> load() async {
    try {
      blocked.value = parse(await AppSettingsRepository.instance.get(key));
    } catch (_) {}
    return blocked.value;
  }

  /// يقرأ داخل معاملة مفتوحة (لا يفتح اتصالاً آخر فيتعطل القفل).
  static Future<bool> loadIn(DatabaseExecutor db) async {
    try {
      final r = await db.query(
        'app_settings',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: [key],
        limit: 1,
      );
      return parse(r.isEmpty ? null : r.first['value'] as String?);
    } catch (_) {
      return true;
    }
  }

  static Future<void> set({required bool blockSales}) async {
    blocked.value = blockSales;
    await AppSettingsRepository.instance.set(key, blockSales ? block : allow);
  }

  /// يجمع الكميات لكل صنف ويعيد النواقص في «المحل» (منه يُخصم كل بيع).
  ///
  /// [needs]: كل سطر بصنفه وكميته بوحدة الأساس (قطعة أو لتر). سطور الصنف
  /// الواحد تُجمع، والبيع بالكرتون يصل هنا قطعاً.
  static Future<List<StockShortage>> shortages(
    DatabaseExecutor db,
    Iterable<StockNeed> needs,
  ) async {
    final need = <(int, StockPlace), double>{};
    final credit = <(int, StockPlace), double>{};
    for (final n in needs) {
      if (n.productId <= 0) continue;
      final k = (n.productId, n.place);
      if (n.qty > 1e-9) need[k] = (need[k] ?? 0) + n.qty;
      if (n.credit > 1e-9) credit[k] = (credit[k] ?? 0) + n.credit;
    }
    if (need.isEmpty) return const [];
    final ids = {for (final k in need.keys) k.$1}.toList();
    final rows = await db.rawQuery(
      'SELECT id, name, qty, ${StockPlace.store.column} AS sq, '
      'IFNULL(trackInventory, 1) AS tr, '
      'IFNULL(stockBaseKind, 0) AS sk FROM products '
      'WHERE id IN (${List.filled(ids.length, '?').join(',')})',
      ids,
    );
    final byId = {for (final r in rows) (r['id'] as num).toInt(): r};
    final out = <StockShortage>[];
    for (final e in need.entries) {
      final r = byId[e.key.$1];
      if (r == null) continue;
      if (((r['tr'] as num?)?.toInt() ?? 1) == 0) continue;
      final onHand = e.key.$2 == StockPlace.shop ? r['qty'] : r['sq'];
      final have = ((onHand as num?)?.toDouble() ?? 0) + (credit[e.key] ?? 0);
      if (have + 1e-9 >= e.value) continue;
      out.add(StockShortage(
        productId: e.key.$1,
        name: (r['name'] ?? '').toString(),
        available: have,
        needed: e.value,
        unit: unitOf((r['sk'] as num?)?.toInt() ?? 0),
        place: e.key.$2,
      ));
    }
    return out;
  }

  /// يرمي [InsufficientStockException] إن كان البيع ممنوعاً وفيه نقص.
  static Future<void> enforce(
    DatabaseExecutor db,
    Iterable<StockNeed> needs,
  ) async {
    if (!await loadIn(db)) return;
    final s = await shortages(db, needs);
    if (s.isNotEmpty) throw InsufficientStockException(s);
  }

  static String unitOf(int stockBaseKind) => switch (stockBaseKind) {
        StockBaseKind.volumeLiter => 'لتر',
        StockBaseKind.weightKg => 'كغم',
        _ => 'قطعة',
      };
}

/// كمية يطلبها البيع من صنف (بوحدة الأساس).
class StockNeed {
  const StockNeed(
    this.productId,
    this.qty, {
    this.credit = 0,
    this.place = StockPlace.shop,
  });
  final int productId;
  final double qty;

  /// المكان الذي يُخصم منه: «المحل» لكل بيع، و«المخزن» لإذن صادر منه.
  final StockPlace place;

  /// ما يعود للرصيد من نفس العملية (تعديل بطاقة صُرف لها سابقاً).
  final double credit;
}

class StockShortage {
  const StockShortage({
    required this.productId,
    required this.name,
    required this.available,
    required this.needed,
    required this.unit,
    this.place = StockPlace.shop,
  });

  final int productId;
  final StockPlace place;
  final String name;
  final double available;
  final double needed;
  final String unit;

  double get missing => needed - (available < 0 ? 0 : available);

  static String n(double v) {
    final r = (v * 1000).roundToDouble() / 1000;
    if (r == r.roundToDouble()) return r.toInt().toString();
    return r.toStringAsFixed(r * 10 == (r * 10).roundToDouble() ? 1 : 2);
  }

  /// «الرصيد 30 قطعة، والمطلوب 48. ينقص 18 قطعة».
  String get message {
    final have = available < 0 ? 0.0 : available;
    final where = place == StockPlace.store ? ' في المخزن' : '';
    return 'الرصيد$where ${n(have)} $unit، والمطلوب ${n(needed)}. '
        'ينقص ${n(missing)} $unit';
  }

  String get line => '«$name»: $message';
}

/// البيع بلا رصيد ممنوع. يرث [FormatException] فتعرضه الشاشات كما تعرض
/// أخطاء الحفظ الأخرى.
class InsufficientStockException extends FormatException {
  InsufficientStockException(this.items) : super(_text(items));

  final List<StockShortage> items;

  static String _text(List<StockShortage> s) {
    const tail = '\nالبيع بلا رصيد ممنوع. سجّل البضاعة أولاً، '
        'أو يغيّر المالك الإعداد من إعدادات المخزون.';
    if (s.length == 1) return 'لا يكفي رصيد ${s.first.line}$tail';
    return 'لا يكفي الرصيد:\n${s.map((e) => '• ${e.line}').join('\n')}$tail';
  }
}
