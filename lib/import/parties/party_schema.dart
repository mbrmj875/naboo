// خطة الاستيراد، المرحلة 3: الزبائن والموردون والسيارات — الحقول المشتركة.
//
// قائمة حقول واحدة، وكل نوع يستعمل جزءاً منها: الزبون (اسم، هاتف، دين)،
// المورد (اسم، هاتف، رصيد له)، السيارة (لوحة، نوع، عداد، صاحبها).

/// ماذا يُستورد من هذا الملف.
enum PartyKind { customer, supplier, vehicle }

extension PartyKindInfo on PartyKind {
  String get labelAr => switch (this) {
    PartyKind.customer => 'الزبائن وديونهم',
    PartyKind.supplier => 'الموردون وأرصدتهم',
    PartyKind.vehicle => 'السيارات',
  };

  String get singularAr => switch (this) {
    PartyKind.customer => 'زبون',
    PartyKind.supplier => 'مورد',
    PartyKind.vehicle => 'سيارة',
  };

  /// قيمة عمود `entity` في سجل الاستيراد.
  String get entity => name;

  List<PartyField> get fields => switch (this) {
    PartyKind.customer => const [
      PartyField.name,
      PartyField.phone,
      PartyField.phone2,
      PartyField.address,
      PartyField.notes,
      PartyField.balance,
      PartyField.currency,
      PartyField.date,
    ],
    PartyKind.supplier => const [
      PartyField.name,
      PartyField.phone,
      PartyField.notes,
      PartyField.balance,
      PartyField.currency,
      PartyField.date,
    ],
    PartyKind.vehicle => const [
      PartyField.plate,
      PartyField.carName,
      PartyField.carModel,
      PartyField.engineSize,
      PartyField.odometer,
      PartyField.date,
      PartyField.name,
      PartyField.phone,
    ],
  };

  bool isRequired(PartyField f) => switch (this) {
    PartyKind.customer || PartyKind.supplier => f == PartyField.name,
    PartyKind.vehicle => f == PartyField.plate,
  };

  /// اسم الحقل حسب النوع (الرصيد للزبون «الدين»، وللمورد «المستحق له»).
  String labelOf(PartyField f) => switch ((this, f)) {
    (PartyKind.customer, PartyField.name) => 'اسم الزبون',
    (PartyKind.supplier, PartyField.name) => 'اسم المورد',
    (PartyKind.vehicle, PartyField.name) => 'اسم صاحب السيارة',
    (PartyKind.vehicle, PartyField.phone) => 'هاتف صاحب السيارة',
    (PartyKind.customer, PartyField.balance) => 'الدين عليه',
    (PartyKind.supplier, PartyField.balance) => 'المستحق له علينا',
    (PartyKind.vehicle, PartyField.date) => 'تاريخ آخر زيارة',
    (_, PartyField.date) => 'تاريخ الرصيد',
    _ => f.labelAr,
  };
}

enum PartyField {
  name,
  phone,
  phone2,
  address,
  notes,
  balance,
  currency,
  date,
  plate,
  carName,
  carModel,
  engineSize,
  odometer,
}

extension PartyFieldInfo on PartyField {
  String get labelAr => switch (this) {
    PartyField.name => 'الاسم',
    PartyField.phone => 'الهاتف',
    PartyField.phone2 => 'هاتف ثانٍ',
    PartyField.address => 'العنوان',
    PartyField.notes => 'ملاحظات',
    PartyField.balance => 'الرصيد',
    PartyField.currency => 'العملة',
    PartyField.date => 'التاريخ',
    PartyField.plate => 'رقم اللوحة',
    PartyField.carName => 'نوع السيارة',
    PartyField.carModel => 'الموديل',
    PartyField.engineSize => 'سعة المحرك',
    PartyField.odometer => 'العداد',
  };
}

/// كلمات العناوين لكل حقل (عربي وإنكليزي ولهجة). الأطول أدق.
const partyKeywords = <PartyField, List<String>>{
  PartyField.name: [
    'اسم الزبون',
    'اسم العميل',
    'اسم المورد',
    'اسم الشركة',
    'اسم صاحب السيارة',
    'صاحب السيارة',
    'الزبون',
    'العميل',
    'المورد',
    'الشركة',
    'الاسم',
    'اسم',
    'الحساب',
    'اسم الحساب',
    'customer name',
    'customer',
    'client',
    'supplier',
    'vendor',
    'owner',
    'name',
  ],
  PartyField.phone: [
    'رقم الهاتف',
    'الهاتف',
    'هاتف',
    'الموبايل',
    'موبايل',
    'رقم الموبايل',
    'الجوال',
    'التلفون',
    'تلفون',
    'الرقم',
    'رقم',
    'phone',
    'mobile',
    'tel',
    'telephone',
    'whatsapp',
  ],
  PartyField.phone2: [
    'هاتف ثاني',
    'هاتف 2',
    'رقم ثاني',
    'رقم اخر',
    'رقم آخر',
    'phone 2',
    'phone2',
    'mobile 2',
  ],
  PartyField.address: [
    'العنوان',
    'عنوان',
    'المنطقة',
    'السكن',
    'address',
    'area',
  ],
  PartyField.notes: [
    'ملاحظات',
    'ملاحظة',
    'الملاحظات',
    'notes',
    'note',
    'remarks',
  ],
  PartyField.balance: [
    'الدين',
    'دين',
    'الديون',
    'المبلغ المتبقي',
    'المتبقي',
    'الباقي',
    'الرصيد',
    'رصيد',
    'المطلوب',
    'عليه',
    'له',
    'المستحق',
    'مستحق',
    'المبلغ',
    'مبلغ',
    'balance',
    'debt',
    'due',
    'amount',
    'owed',
  ],
  PartyField.currency: ['العملة', 'عملة', 'currency', 'cur'],
  PartyField.date: [
    'التاريخ',
    'تاريخ',
    'تاريخ اخر زيارة',
    'تاريخ آخر زيارة',
    'اخر زيارة',
    'آخر زيارة',
    'اخر تبديل',
    'آخر تبديل',
    'تاريخ التبديل',
    'date',
    'last visit',
  ],
  PartyField.plate: [
    'رقم اللوحة',
    'اللوحة',
    'لوحة',
    'رقم السيارة',
    'السيارة رقم',
    'plate',
    'plate number',
    'car number',
  ],
  PartyField.carName: [
    'نوع السيارة',
    'السيارة',
    'سيارة',
    'الماركة',
    'ماركة',
    'الشركة المصنعة',
    'car',
    'make',
    'vehicle',
  ],
  PartyField.carModel: ['الموديل', 'موديل', 'سنة الصنع', 'model', 'year'],
  PartyField.engineSize: [
    'سعة المحرك',
    'المحرك',
    'محرك',
    'سي سي',
    'engine',
    'cc',
  ],
  PartyField.odometer: [
    'العداد',
    'عداد',
    'الكيلومترات',
    'كيلومتر',
    'الكيلو',
    'قراءة العداد',
    'odometer',
    'mileage',
    'km',
  ],
};
