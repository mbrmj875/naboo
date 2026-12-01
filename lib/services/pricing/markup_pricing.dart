/// نسبة الربح لكل صنف (1-أ في خطة مصاريف القائمة).
///
/// النسبة على سعر الشراء: 10,000 و20٪ = 12,000.
/// البيع المقترح يُقرَّب لأقرب 250 دينار للأعلى.
class MarkupPricing {
  MarkupPricing._();

  /// خطوة التقريب بالدينار.
  static const int roundStep = 250;

  /// أعلى نسبة مقبولة، حتى لا يُكتب رقم خاطئ كبير.
  static const double maxPercent = 1000;

  /// سعر البيع من الشراء والنسبة، مقرّباً لأقرب 250 للأعلى.
  /// يرجع `null` إن كان الشراء صفراً أو النسبة غير صالحة.
  static int? sellFromMarkup(num buy, num percent) {
    if (!(buy > 0) || !percent.isFinite || percent < 0) return null;
    if (percent > maxPercent) return null;
    final raw = buy * (1 + percent / 100);
    // يُطرح جزء صغير جداً قبل التقريب للأعلى، حتى لا يقفز 12,000.0000001 إلى 12,250.
    final steps = ((raw - 1e-6) / roundStep).ceil();
    final v = steps * roundStep;
    return v < roundStep ? roundStep : v;
  }

  /// أقل سعر بيع يتبع النسبة: حين يتغير البيع بسبب النسبة، يحافظ أقل سعر
  /// على نسبته من البيع القديم، مقرّباً لأقرب 250 للأسفل، ولا يزيد على البيع.
  /// أقل سعر فارغ يبقى فارغاً (`null`).
  static int? minSellFollowing({
    required num oldSell,
    required num oldMin,
    required int newSell,
  }) {
    if (!(oldMin > 0) || newSell <= 0) return null;
    final ratio = oldSell > 0 ? (oldMin / oldSell).clamp(0.0, 1.0) : 1.0;
    final raw = newSell * ratio;
    final down = ((raw + 1e-6) / roundStep).floor() * roundStep;
    final v = down > 0 ? down : raw.round();
    return v > newSell ? newSell : v;
  }

  /// النسبة من الشراء والبيع. يرجع `null` إن كان الشراء صفراً.
  static double? markupFromPrices(num buy, num sell) {
    if (!(buy > 0) || !sell.isFinite) return null;
    return (sell - buy) / buy * 100;
  }

  /// قراءة ما كتبه الشخص: «20» أو «12.5» أو «٢٠». الفارغ = `null`.
  static double? parsePercent(String raw) {
    var t = raw.trim().replaceAll('٪', '').replaceAll('%', '');
    const ar = '٠١٢٣٤٥٦٧٨٩';
    for (var i = 0; i < ar.length; i++) {
      t = t.replaceAll(ar[i], '$i');
    }
    t = t.replaceAll('٫', '.').replaceAll(',', '.');
    if (t.isEmpty) return null;
    final v = double.tryParse(t);
    if (v == null || !v.isFinite || v < 0 || v > maxPercent) return null;
    return v;
  }

  /// عرض النسبة: «20» أو «12.5».
  static String format(double percent) {
    final r = (percent * 10).round() / 10;
    return (r - r.round()).abs() < 1e-9 ? '${r.round()}' : r.toStringAsFixed(1);
  }
}
