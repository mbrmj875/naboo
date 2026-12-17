/// خصم البيع المباشر: على الفاتورة كلها، بمبلغ أو بنسبة.
///
/// الخصم لا يمس سعر المنتج ولا سعر شرائه: الأسطر تبقى بأسعارها، ويُحفظ
/// الخصم على الفاتورة فقط. هذا الملف حساب خالص بلا قاعدة بيانات، تستعمله
/// الشاشة للعرض والخدمة للتحقق قبل الحفظ.
library;

enum DirectSaleDiscountMode { amount, percent }

/// تكلفة سطر في السلة. [costFils] = null حين لا يُعرف سعر شراء المنتج.
class DirectSaleLineCost {
  const DirectSaleLineCost({
    required this.name,
    required this.saleFils,
    required this.costFils,
  });

  final String name;
  final int saleFils;
  final int? costFils;
}

/// ما أدخله المستخدم: مبلغ بالدينار أو نسبة مئوية.
class DirectSaleDiscountInput {
  const DirectSaleDiscountInput({
    this.mode = DirectSaleDiscountMode.amount,
    this.value = 0,
  });

  static const none = DirectSaleDiscountInput();

  final DirectSaleDiscountMode mode;

  /// مبلغ بالدينار (وضع المبلغ) أو نسبة 0–100 (وضع النسبة).
  final double value;

  bool get isEmpty => !(value > 0);

  /// الخصم بالفلس من مجموع الأسطر. النسبة تُقرَّب لأقرب دينار.
  int discountFils(int subtotalFils) {
    if (subtotalFils <= 0 || isEmpty || value.isNaN || value.isInfinite) {
      return 0;
    }
    final raw = switch (mode) {
      DirectSaleDiscountMode.amount => value * 1000,
      DirectSaleDiscountMode.percent =>
        subtotalFils * value.clamp(0, 100) / 100,
    };
    final dinars = (raw / 1000).round();
    final fils = dinars * 1000;
    return fils.clamp(0, subtotalFils);
  }
}

/// نتيجة حساب الخصم على سلة.
class DirectSaleDiscountQuote {
  const DirectSaleDiscountQuote({
    required this.subtotalFils,
    required this.discountFils,
    required this.knownCostFils,
    required this.unknownCostNames,
  });

  factory DirectSaleDiscountQuote.compute({
    required List<DirectSaleLineCost> lines,
    required DirectSaleDiscountInput input,
  }) {
    var subtotal = 0;
    var cost = 0;
    final unknown = <String>[];
    for (final l in lines) {
      subtotal += l.saleFils;
      final c = l.costFils;
      if (c == null) {
        if (!unknown.contains(l.name)) unknown.add(l.name);
      } else {
        cost += c;
      }
    }
    return DirectSaleDiscountQuote(
      subtotalFils: subtotal,
      discountFils: input.discountFils(subtotal),
      knownCostFils: cost,
      unknownCostNames: unknown,
    );
  }

  final int subtotalFils;
  final int discountFils;

  /// مجموع تكلفة الأسطر المعروفة تكلفتها فقط.
  final int knownCostFils;

  /// أصناف بلا سعر شراء: لا يُعرف إن كان بيعها بخسارة.
  final List<String> unknownCostNames;

  int get totalFils => subtotalFils - discountFils;

  bool get hasDiscount => discountFils > 0;

  /// النسبة المكافئة للمبلغ — تُحفظ في الفاتورة حتى يرد الإرجاع حصته.
  double get percent =>
      subtotalFils <= 0 ? 0 : discountFils * 100 / subtotalFils;

  /// أقصى خصم بلا خسارة = الربح كله (الأصناف بلا تكلفة تُعامل كأنها بلا تكلفة).
  int get maxNoLossFils {
    final m = subtotalFils - knownCostFils;
    return m < 0 ? 0 : m;
  }

  /// الربح بعد الخصم (على الأصناف المعروفة تكلفتها).
  int get profitAfterFils => totalFils - knownCostFils;

  /// الخصم يجعل البيع تحت سعر الشراء.
  bool get belowCost => hasDiscount && discountFils > maxNoLossFils;

  /// الخسارة بالفلس إن كان تحت التكلفة.
  int get lossFils => belowCost ? discountFils - maxNoLossFils : 0;

  bool get hasUnknownCost => unknownCostNames.isNotEmpty;
}

/// من يحتاج موافقة على الخصم.
enum DirectSaleDiscountApproval {
  /// لا خصم، أو مالك، أو موظف كامل الصلاحية والخصم ضمن الربح.
  none,

  /// موظف محدود: يوافق المالك أو موظف كامل الصلاحية.
  staff,

  /// تحت سعر الشراء: المالك وحده.
  owner,
}

DirectSaleDiscountApproval directSaleDiscountApproval({
  required DirectSaleDiscountQuote quote,
  required bool isOwner,
  required bool elevated,
}) {
  if (!quote.hasDiscount || isOwner) return DirectSaleDiscountApproval.none;
  if (quote.belowCost) return DirectSaleDiscountApproval.owner;
  if (elevated) return DirectSaleDiscountApproval.none;
  return DirectSaleDiscountApproval.staff;
}
