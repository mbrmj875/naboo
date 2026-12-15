import 'app_settings_repository.dart';
import 'inventory_product_settings.dart';
import 'tenant_context_service.dart';
import '../verticals/_contract/vertical_registry.dart';

/// حقول شاشة «إضافة منتج»: أيها يظهر وأيها يُخفى، لكل محل.
///
/// يُحفظ في `app_settings` بمفتاح المحل، فينتقل بين الأجهزة مع المزامنة
/// كباقي إعدادات المخزون. الإخفاء عرض فقط: الحقل المخفي يبقى في البيانات،
/// ويظهر من جديد إن كان فيه شيء مكتوب أو كان إلزامياً في الإعدادات.
enum AddProductFieldGroup { identity, pricing, inventory }

class AddProductFieldSpec {
  const AddProductFieldSpec({
    required this.id,
    required this.label,
    required this.hint,
    required this.group,
    this.storageKey,
    this.requireKey,
    this.underExtra = false,
  });

  /// المعرّف الذي يستعمله المساعد والاختبارات.
  final String id;
  final String label;
  final String hint;
  final AddProductFieldGroup group;

  /// مفتاح الإظهار. null: حقل أساسي لا يُخفى.
  final String? storageKey;

  /// مفتاح «إلزامي عند الحفظ»: إن كان مشغّلاً يبقى الحقل ظاهراً، وإخفاء
  /// الحقل يطفئه.
  final String? requireKey;

  /// تحت مفتاح «الحقول الإضافية» القديم في «إعدادات المنتجات».
  final bool underExtra;

  bool get locked => storageKey == null;
}

abstract final class AddProductFields {
  static const description = 'description';
  static const image = 'image';
  static const category = 'category';
  static const brand = 'brand';
  static const warehouse = 'warehouse';
  static const extraUnits = 'extra_units';
  static const supplier = 'supplier';
  static const barcode = 'barcode';
  static const advancedPricing = 'advanced_pricing';
  static const lowStock = 'low_stock';
  static const datesWeight = 'dates_weight';
  static const internalNotes = 'internal_notes';
  static const tags = 'tags';

  static const _p = 'inv.add_product.show_';

  /// الحقول التي يقدر المحل يخفيها، بترتيب ظهورها في الشاشة.
  static const optional = <AddProductFieldSpec>[
    AddProductFieldSpec(
      id: description,
      label: 'الوصف',
      hint: 'نص حر تحت اسم المنتج',
      group: AddProductFieldGroup.identity,
      storageKey: '${_p}description',
    ),
    AddProductFieldSpec(
      id: image,
      label: 'صورة المنتج',
      hint: 'صورة من الكاميرا أو المعرض',
      group: AddProductFieldGroup.identity,
      storageKey: InventoryProductSettingsKeys.addShowImageField,
      requireKey: InventoryProductSettingsKeys.addRequireImage,
    ),
    AddProductFieldSpec(
      id: category,
      label: 'التصنيف',
      hint: 'فئة المنتج',
      group: AddProductFieldGroup.identity,
      storageKey: '${_p}category',
    ),
    AddProductFieldSpec(
      id: brand,
      label: 'الماركة',
      hint: 'العلامة التجارية',
      group: AddProductFieldGroup.identity,
      storageKey: '${_p}brand',
    ),
    AddProductFieldSpec(
      id: warehouse,
      label: 'المخزن',
      hint: 'المخفي يأخذ المخزن الافتراضي',
      group: AddProductFieldGroup.identity,
      storageKey: '${_p}warehouse',
      requireKey: InventoryProductSettingsKeys.addRequireWarehouse,
    ),
    AddProductFieldSpec(
      id: extraUnits,
      label: 'وحدات بيع إضافية',
      hint: 'كارتون، علبة… (تبقى ظاهرة لأصناف اللتر)',
      group: AddProductFieldGroup.identity,
      storageKey: '${_p}extra_units',
    ),
    AddProductFieldSpec(
      id: supplier,
      label: 'معلومات المورد',
      hint: 'المورد وكود المورد',
      group: AddProductFieldGroup.identity,
      storageKey: '${_p}supplier',
      requireKey: InventoryProductSettingsKeys.addRequireSupplier,
    ),
    AddProductFieldSpec(
      id: barcode,
      label: 'الباركود',
      hint: 'قراءة أو توليد باركود',
      group: AddProductFieldGroup.identity,
      storageKey: InventoryProductSettingsKeys.addShowBarcodeField,
      requireKey: InventoryProductSettingsKeys.addRequireBarcode,
    ),
    AddProductFieldSpec(
      id: advancedPricing,
      label: 'التسعير المتقدم',
      hint: 'الضريبة والخصم وأقل سعر ونسبة الربح',
      group: AddProductFieldGroup.pricing,
      storageKey: InventoryProductSettingsKeys.addShowAdvancedPricing,
    ),
    AddProductFieldSpec(
      id: lowStock,
      label: 'تنبيه نقص المخزون',
      hint: 'المخفي يبقى على القيمة الافتراضية',
      group: AddProductFieldGroup.inventory,
      storageKey: '${_p}low_stock',
    ),
    AddProductFieldSpec(
      id: datesWeight,
      label: 'الوزن وتواريخ الإنتاج والانتهاء',
      hint: 'مع تنبيه الصلاحية',
      group: AddProductFieldGroup.inventory,
      storageKey: InventoryProductSettingsKeys.addShowDatesWeight,
      underExtra: true,
    ),
    AddProductFieldSpec(
      id: internalNotes,
      label: 'ملاحظات داخلية',
      hint: 'للفريق فقط',
      group: AddProductFieldGroup.inventory,
      storageKey: '${_p}internal_notes',
      underExtra: true,
    ),
    AddProductFieldSpec(
      id: tags,
      label: 'الوسوم',
      hint: 'كلمات للبحث والتصفية',
      group: AddProductFieldGroup.inventory,
      storageKey: '${_p}tags',
      underExtra: true,
    ),
  ];

  /// الحقول الأساسية: تظهر دائماً ولا مفتاح لها.
  static const required = <AddProductFieldSpec>[
    AddProductFieldSpec(
      id: 'name',
      label: 'اسم المنتج',
      hint: 'أساسي',
      group: AddProductFieldGroup.identity,
    ),
    AddProductFieldSpec(
      id: 'stock_type',
      label: 'نوع المخزون',
      hint: 'يحدد قطعة أو لتر أو عائلة زيت',
      group: AddProductFieldGroup.identity,
    ),
    AddProductFieldSpec(
      id: 'buy_price',
      label: 'سعر الشراء',
      hint: 'أساسي',
      group: AddProductFieldGroup.pricing,
    ),
    AddProductFieldSpec(
      id: 'sell_price',
      label: 'سعر البيع',
      hint: 'أساسي',
      group: AddProductFieldGroup.pricing,
    ),
    AddProductFieldSpec(
      id: 'qty',
      label: 'الكمية في المخزون',
      hint: 'أساسي',
      group: AddProductFieldGroup.inventory,
    ),
    AddProductFieldSpec(
      id: 'track_inventory',
      label: 'تتبع المخزون',
      hint: 'أساسي',
      group: AddProductFieldGroup.inventory,
    ),
  ];

  static AddProductFieldSpec? byId(String? id) {
    for (final s in optional) {
      if (s.id == id) return s;
    }
    for (final s in required) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// كل المفاتيح التي تُقرأ لحساب الظهور.
  static List<String> get storageKeys => {
    for (final s in optional) ...[
      s.storageKey!,
      if (s.requireKey != null) s.requireKey!,
    ],
    InventoryProductSettingsKeys.addShowExtraFields,
  }.toList();
}

/// ما يظهر في «إضافة منتج» بحسب إعدادات المحل.
class AddProductFieldVisibility {
  const AddProductFieldVisibility._(
    this._own, {
    required this.extraOn,
    required this.requiredIds,
  });

  /// كل شيء ظاهر: قبل التحميل وفي غياب الإعدادات.
  static const allVisible = AddProductFieldVisibility._(
    {},
    extraOn: true,
    requiredIds: {},
  );

  final Map<String, bool> _own;
  final bool extraOn;

  /// حقول عليها «إلزامي عند الحفظ».
  final Set<String> requiredIds;

  factory AddProductFieldVisibility.fromRaw(
    Map<String, String?> raw, {
    bool datesWeightDefault = true,
  }) {
    bool b(String k, bool d) {
      final v = raw[k]?.trim();
      if (v == null || v.isEmpty) return d;
      return v == '1' || v == 'true';
    }

    final own = <String, bool>{};
    final req = <String>{};
    for (final s in AddProductFields.optional) {
      final def = s.id == AddProductFields.datesWeight
          ? datesWeightDefault
          : true;
      own[s.id] = b(s.storageKey!, def);
      if (s.requireKey != null && b(s.requireKey!, false)) req.add(s.id);
    }
    return AddProductFieldVisibility._(
      own,
      extraOn: b(InventoryProductSettingsKeys.addShowExtraFields, true),
      requiredIds: req,
    );
  }

  /// قيمة المفتاح كما تظهر في شاشة الإعدادات.
  bool isOn(String id) {
    final spec = AddProductFields.byId(id);
    if (spec == null) return true;
    if (spec.locked) return true;
    final own = _own[id] ?? true;
    return spec.underExtra ? (extraOn && own) : own;
  }

  /// هل يظهر الحقل في الشاشة؟ يظهر المخفي إن كان فيه قيمة أو كان إلزامياً،
  /// فلا يضيع شيء ولا يُطلب حقل لا يُرى.
  bool show(String id, {bool hasValue = false}) =>
      isOn(id) || hasValue || requiredIds.contains(id);

  int get hiddenCount =>
      AddProductFields.optional.where((s) => !isOn(s.id)).length;

  static Future<AddProductFieldVisibility> load(
    AppSettingsRepository repo,
  ) async {
    final tenantId = TenantContextService.instance.activeTenantId;
    final raw = <String, String?>{};
    for (final k in AddProductFields.storageKeys) {
      raw[k] = await repo.getForTenant(k, tenantId: tenantId);
    }
    return AddProductFieldVisibility.fromRaw(
      raw,
      datesWeightDefault: InventoryProductSettingsData.datesWeightDefaultFor(
        VerticalRegistry.instance.activeVerticalId,
      ),
    );
  }

  /// يغيّر ظهور حقل ويرجع الحالة الجديدة. الحقل الأساسي يُرفض.
  static Future<AddProductFieldVisibility> setShown(
    AppSettingsRepository repo,
    String id,
    bool on,
  ) async {
    final spec = AddProductFields.byId(id);
    if (spec == null || spec.locked) {
      throw ArgumentError.value(id, 'id', 'حقل أساسي لا يُخفى');
    }
    final tenantId = TenantContextService.instance.activeTenantId;
    Future<void> s(String k, bool v) =>
        repo.setForTenant(k, v ? '1' : '0', tenantId: tenantId);

    final before = await load(repo);
    if (!on && spec.requireKey != null) {
      await s(spec.requireKey!, false);
    }
    if (on && spec.underExtra && !before.extraOn) {
      // المفتاح القديم كان يخفي الثلاثة معاً: نشغّله ونبقي البقية كما تُرى.
      for (final other in AddProductFields.optional) {
        if (other.underExtra && other.id != id) {
          await s(other.storageKey!, false);
        }
      }
      await s(InventoryProductSettingsKeys.addShowExtraFields, true);
    }
    await s(spec.storageKey!, on);
    return load(repo);
  }
}
