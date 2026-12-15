/// ك1: فهرس الإعدادات التي يقرؤها المساعد ويغيّرها ببطاقة تأكيد.
///
/// كل إعداد هنا مربوط بدالة حفظ شاشته نفسها (في `DeviceExecPort`)، وبشرط ظهوره
/// نفسه في شاشة الإعدادات: ما يراه المالك وحده يبقى للمالك وحده. الإعداد غير
/// الموجود هنا تُفتح شاشته (ui_navigate) ويُكمله المستخدم بيده.
library;

import '../../navigation/content_navigation.dart';
import '../../services/add_product_fields.dart';

enum AssistantSettingKind { toggle, choice }

class AssistantSettingSpec {
  const AssistantSettingSpec({
    required this.key,
    required this.label,
    required this.kind,
    required this.routeId,
    this.choices = const {},
    this.ownerOnly = false,
    this.onLabel = 'مفعّل',
    this.offLabel = 'مطفأ',
  });

  final String key;
  final String label;
  final AssistantSettingKind kind;

  /// شاشة الإعداد، لمن يريد أن يراه بنفسه.
  final String routeId;

  /// للاختيار: المعرّف ← الاسم الذي يقوله المستخدم.
  final Map<String, String> choices;
  final bool ownerOnly;
  final String onLabel;
  final String offLabel;

  String display(Object? v) => switch (kind) {
    AssistantSettingKind.toggle => v == true ? onLabel : offLabel,
    AssistantSettingKind.choice => choices['$v'] ?? '$v',
  };

  static const _on = {
    'true',
    '1',
    'on',
    'yes',
    'تفعيل',
    'مفعل',
    'مفعّل',
    'شغل',
    'شغّل',
    'نعم',
    'داكن',
    'ليلي',
    'ظاهر',
    'اظهر',
    'أظهر',
    'إظهار',
    'اظهار',
  };
  static const _off = {
    'false',
    '0',
    'off',
    'no',
    'إيقاف',
    'ايقاف',
    'مطفأ',
    'اطفي',
    'طفي',
    'لا',
    'فاتح',
    'نهاري',
    'مخفي',
    'اخفي',
    'أخفِ',
    'اخف',
    'إخفاء',
    'اخفاء',
  };

  /// القيمة كما فهمها النموذج أو كما قالها المستخدم، أو null إن لم تُفهم.
  Object? parse(Object? raw) {
    if (raw == null) return null;
    if (kind == AssistantSettingKind.toggle) {
      if (raw is bool) return raw;
      final t = '$raw'.trim().toLowerCase();
      if (_on.contains(t)) return true;
      if (_off.contains(t)) return false;
      return null;
    }
    final t = '$raw'.trim();
    if (choices.containsKey(t)) return t;
    for (final e in choices.entries) {
      if (e.value == t ||
          e.value.contains(t) ||
          (t.length > 2 && t.contains(e.value))) {
        return e.key;
      }
    }
    return null;
  }
}

abstract final class AssistantSettingsCatalog {
  static const darkMode = 'dark_mode';
  static const compactSnack = 'compact_snack';
  static const debtsEnabled = 'debts_enabled';
  static const colorPalette = 'color_palette';
  static const carRecordQr = 'car_record_qr';
  static const carRecordAutoFirst = 'car_record_auto_first';

  /// «حقول إضافة منتج»: مفتاح لكل حقل اختياري، مثل add_product_description.
  static const addProductFieldPrefix = 'add_product_';

  static String addProductFieldKey(String fieldId) =>
      '$addProductFieldPrefix$fieldId';

  /// معرّف الحقل من مفتاح الإعداد، أو null إن لم يكن من حقول إضافة منتج.
  static String? addProductFieldId(String key) {
    if (!key.startsWith(addProductFieldPrefix)) return null;
    final id = key.substring(addProductFieldPrefix.length);
    final spec = AddProductFields.byId(id);
    return spec == null || spec.locked ? null : id;
  }

  static final all = <AssistantSettingSpec>[
    ..._base,
    for (final f in AddProductFields.optional)
      AssistantSettingSpec(
        key: addProductFieldKey(f.id),
        label: 'حقل «${f.label}» في إضافة منتج',
        kind: AssistantSettingKind.toggle,
        routeId: AppContentRoutes.inventorySettings,
        ownerOnly: true,
        onLabel: 'ظاهر',
        offLabel: 'مخفي',
      ),
  ];

  static const _base = <AssistantSettingSpec>[
    AssistantSettingSpec(
      key: darkMode,
      label: 'الوضع الداكن',
      kind: AssistantSettingKind.toggle,
      routeId: 'app_settings',
      onLabel: 'داكن',
      offLabel: 'فاتح (نهاري)',
    ),
    AssistantSettingSpec(
      key: compactSnack,
      label: 'التنبيهات المختصرة',
      kind: AssistantSettingKind.toggle,
      routeId: 'app_settings',
    ),
    AssistantSettingSpec(
      key: debtsEnabled,
      label: 'الديون (البيع الآجل)',
      kind: AssistantSettingKind.toggle,
      routeId: 'app_settings',
      ownerOnly: true,
    ),
    // نفس معرّفات SalePaletteIds.builtIn (المخصص يبقى بشاشته).
    AssistantSettingSpec(
      key: colorPalette,
      label: 'ألوان التطبيق',
      kind: AssistantSettingKind.choice,
      routeId: 'app_settings_sale_pos_appearance',
      choices: {
        'royal': 'كحلي ملكي',
        'midnight': 'منتصف الليل',
        'ocean': 'محيط',
        'forest': 'غابة',
        'wine': 'نبيذي',
        'charcoal': 'فحمي',
        'slate': 'أردوازي',
        'copper': 'نحاسي',
      },
    ),
    AssistantSettingSpec(
      key: carRecordQr,
      label: 'سجل السيارة برمز QR (ملصق بعد البيع)',
      kind: AssistantSettingKind.toggle,
      routeId: AppContentRoutes.printing,
      ownerOnly: true,
    ),
    AssistantSettingSpec(
      key: carRecordAutoFirst,
      label: 'طباعة ملصق السيارة تلقائياً في أول زيارة (وإلا يُسأل الموظف)',
      kind: AssistantSettingKind.toggle,
      routeId: AppContentRoutes.printing,
      ownerOnly: true,
    ),
  ];

  static AssistantSettingSpec? byKey(String? key) {
    for (final s in all) {
      if (s.key == key) return s;
    }
    return null;
  }
}
