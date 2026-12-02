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
  // التعبئات الإضافية والأسعار الخاصة (المربع وملفات مثله).
  packBarcode,
  pack2,
  pack2Size,
  pack2Price,
  pack2Barcode,
  wholesalePrice,
  privatePrice,
  packWholesale,
  packPrivate,
  brand,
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
    ProductField.packBarcode => 'باركود العبوة',
    ProductField.pack2 => 'العبوة الثانية (مثل: دبة 5)',
    ProductField.pack2Size => 'عدد الحبات في العبوة الثانية',
    ProductField.pack2Price => 'سعر العبوة الثانية',
    ProductField.pack2Barcode => 'باركود العبوة الثانية',
    ProductField.wholesalePrice => 'سعر الجملة',
    ProductField.privatePrice => 'السعر الخاص',
    ProductField.packWholesale => 'سعر جملة العبوة',
    ProductField.packPrivate => 'السعر الخاص للعبوة',
    ProductField.brand => 'الماركة',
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
    ProductField.pack2Size ||
    ProductField.pack2Price ||
    ProductField.wholesalePrice ||
    ProductField.privatePrice ||
    ProductField.packWholesale ||
    ProductField.packPrivate ||
    ProductField.minQty => true,
    _ => false,
  };
}
