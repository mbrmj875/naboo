/// حصة خصم الفاتورة الأصلية التي تُطرح من مبلغ الإرجاع.
///
/// خصم البيع العادي يُحفظ بنسبته، أما خصم بطاقة الزيت والبيع المباشر
/// فقد يُحفظ مبلغاً بلا نسبة (الفواتير القديمة). لذلك تُستعمل النسبة إن وُجدت،
/// وإلا تُحسب من المبلغ ÷ مجموع الأسطر، حتى لا يُرَدّ للزبون أكثر مما دفع.
double returnDiscountRatio({
  required double discountPercent,
  required double discount,
  required double originalLinesSubtotal,
}) {
  if (discountPercent > 0) return (discountPercent / 100).clamp(0.0, 1.0);
  if (discount <= 0 || originalLinesSubtotal <= 0) return 0;
  return (discount / originalLinesSubtotal).clamp(0.0, 1.0);
}
