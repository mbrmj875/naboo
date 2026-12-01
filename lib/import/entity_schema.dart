// خطة الاستيراد، المرحلة 1: حقول المادة التي يمكن ربط أعمدة الملف بها.

enum ProductField {
  name,
  barcode,
  category,
  buyPrice,
  sellPrice,
  qty,
  unit,
  pack,
  packSize,
  packPrice,
  supplier,
  minQty,
}

extension ProductFieldInfo on ProductField {
  String get labelAr => switch (this) {
    ProductField.name => 'اسم المادة',
    ProductField.barcode => 'الباركود',
    ProductField.category => 'التصنيف',
    ProductField.buyPrice => 'سعر الشراء',
    ProductField.sellPrice => 'سعر البيع',
    ProductField.qty => 'الكمية',
    ProductField.unit => 'وحدة البيع',
    ProductField.pack => 'العبوة (مثل: كارتون 24)',
    ProductField.packSize => 'عدد الحبات في العبوة',
    ProductField.packPrice => 'سعر العبوة',
    ProductField.supplier => 'المورد',
    ProductField.minQty => 'حد النقص',
  };

  /// بلا اسم لا تُعرف المادة، وبلا سعر بيع لا تُباع.
  bool get required =>
      this == ProductField.name || this == ProductField.sellPrice;

  bool get isNumber => switch (this) {
    ProductField.buyPrice ||
    ProductField.sellPrice ||
    ProductField.qty ||
    ProductField.packSize ||
    ProductField.packPrice ||
    ProductField.minQty => true,
    _ => false,
  };
}
