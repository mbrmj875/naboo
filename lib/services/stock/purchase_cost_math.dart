/// حساب مصاريف قائمة المشتريات (الكلفة الواصلة).
///
/// كل المبالغ بالفلس (1 دينار = 1000 فلس) حتى يساوي مجموع الحصص مبلغ
/// المصروف بالضبط. لا يلمس القاعدة.
library;

/// سطر من القائمة كما يراه التوزيع.
class CostLine {
  const CostLine({
    required this.gid,
    required this.qty,
    required this.unitCostFils,
  });

  final String gid;
  final double qty;
  final int unitCostFils;

  /// مبلغ السطر بالفلس.
  int get valueFils => (qty * unitCostFils).round();
}

/// مصروف على القائمة.
class CostItem {
  const CostItem({
    required this.gid,
    required this.amountFils,
    this.excluded = const {},
  });

  final String gid;
  final int amountFils;

  /// سطور مستثناة من هذا المصروف.
  final Set<String> excluded;
}

/// نتيجة مصروف متأخر على سطر واحد.
class LateShare {
  const LateShare({
    required this.shareFils,
    required this.capitalizedFils,
    required this.expensedFils,
    required this.remaining,
    required this.avgBefore,
    required this.avgAfter,
  });

  final int shareFils;

  /// ما دخل في كلفة ما بقي من البضاعة.
  final int capitalizedFils;

  /// حصة ما بيع: مصروف عادي يُخصم من الربح.
  final int expensedFils;

  /// القطع التي حملت الكلفة (الباقي من بضاعة القائمة).
  final double remaining;
  final double avgBefore;
  final double avgAfter;
}

abstract final class PurchaseCostMath {
  /// توزيع مصروف واحد على السطور المشمولة بنسبة مبالغها.
  ///
  /// ما يبقى من التقريب يُضاف إلى أكبر سطر. إن كانت كل المبالغ صفراً تُوزَّع
  /// بالكمية. سطر لا يُشمل لا يظهر في النتيجة.
  static Map<String, int> allocateOne(CostItem cost, List<CostLine> lines) {
    final inc = [
      for (final l in lines)
        if (!cost.excluded.contains(l.gid) && l.qty > 1e-9) l,
    ];
    if (inc.isEmpty || cost.amountFils == 0) return const {};
    var weights = [for (final l in inc) l.valueFils.toDouble()];
    var total = weights.fold<double>(0, (s, w) => s + w);
    if (total <= 0) {
      weights = [for (final l in inc) l.qty];
      total = weights.fold<double>(0, (s, w) => s + w);
    }
    final out = <String, int>{};
    var used = 0;
    var biggest = 0;
    for (var i = 0; i < inc.length; i++) {
      final share = (cost.amountFils * weights[i] / total).floor();
      out[inc[i].gid] = share;
      used += share;
      if (weights[i] > weights[biggest]) biggest = i;
    }
    final rest = cost.amountFils - used;
    if (rest != 0) {
      out[inc[biggest].gid] = out[inc[biggest].gid]! + rest;
    }
    return out;
  }

  /// مجموع حصص كل سطر من كل المصاريف.
  static Map<String, int> allocate(
    List<CostItem> costs,
    List<CostLine> lines,
  ) {
    final out = <String, int>{for (final l in lines) l.gid: 0};
    for (final c in costs) {
      allocateOne(c, lines).forEach((k, v) => out[k] = (out[k] ?? 0) + v);
    }
    return out;
  }

  /// الكلفة الواصلة للوحدة بالفلس: الشراء + حصة السطر ÷ الكمية.
  static int landedUnitFils(CostLine line, int shareFils) {
    if (line.qty <= 1e-9) return line.unitCostFils;
    return line.unitCostFils + (shareFils / line.qty).round();
  }

  /// مصروف بعد الاستلام على سطر واحد.
  ///
  /// الباقي من بضاعة القائمة = أقل من (الرصيد الآن، كمية السطر). الجزء الذي
  /// يحمله الباقي يدخل في المتوسط، والباقي مصروف عادي.
  static LateShare late({
    required int shareFils,
    required double lineQty,
    required double onHand,
    required double avgCost,
  }) {
    var remaining = onHand < lineQty ? onHand : lineQty;
    if (remaining < 0) remaining = 0;
    final cap = lineQty <= 1e-9 ? 0 : (shareFils * remaining / lineQty).round();
    final avgAfter = onHand > 1e-9 && cap != 0
        ? avgCost + (cap / 1000.0) / onHand
        : avgCost;
    return LateShare(
      shareFils: shareFils,
      capitalizedFils: cap,
      expensedFils: shareFils - cap,
      remaining: remaining,
      avgBefore: avgCost,
      avgAfter: avgAfter,
    );
  }

  /// عكس توزيع: يطرح من المتوسط ما بقي في الرصيد مما دخل الكلفة.
  ///
  /// [remaining]: القطع التي حملت الكلفة عند التوزيع. ما بيع منها منذ ذلك
  /// الوقت ([soldFils]) دخل كلفة البيع، فيُعاد للربح عند الحذف.
  static ({int heldFils, int soldFils, double avgAfter}) reverse({
    required int capitalizedFils,
    required double remaining,
    required double onHand,
    required double avgCost,
  }) {
    if (capitalizedFils == 0 || remaining <= 1e-9) {
      return (heldFils: 0, soldFils: capitalizedFils, avgAfter: avgCost);
    }
    var held = onHand < remaining ? onHand : remaining;
    if (held < 0) held = 0;
    final heldFils = (capitalizedFils * held / remaining).round();
    final avgAfter = onHand > 1e-9
        ? avgCost - (heldFils / 1000.0) / onHand
        : avgCost;
    return (
      heldFils: heldFils,
      soldFils: capitalizedFils - heldFils,
      avgAfter: avgAfter < 0 ? 0 : avgAfter,
    );
  }
}
